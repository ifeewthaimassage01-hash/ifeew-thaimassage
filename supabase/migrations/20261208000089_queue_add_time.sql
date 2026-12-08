-- =============================================================================
-- 089 — "ต่อเวลา" = เพิ่มเวลาในรายการเดิม (บริการเดิม ระยะเวลายาวขึ้น ราคา/ค่ามือตามเมนู)
--   ส่วนการต่อด้วยรายการใหม่ (queue_extend เดิม) เปลี่ยนชื่อบนหน้าจอเป็น "เพิ่มบริการ"
--   * พนักงานทำได้ เฉพาะคิวที่กำลังนวด
--   * บิลที่ยังไม่ได้รับเงิน → ยกเลิกใบเดิม (หน้าชำระเงินออกใหม่เอง) · รับเงินแล้ว → ต่อเวลาไม่ได้ ให้ใช้ "เพิ่มบริการ"
--   * ถ้ามีบริการที่เพิ่มต่อคิวไว้ จะเลื่อนเวลาของรายการนั้นออกไปเท่ากัน
-- =============================================================================

create or replace function public.queue_add_time_options(p_queue_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  q  public.queue_items;
  i  public.service_order_items;
begin
  select * into q from public.queue_items where id = p_queue_id;
  if q.id is null then
    raise exception 'ไม่พบคิว' using errcode = 'no_data_found';
  end if;
  perform private.require_branch_access(q.branch_id);
  select * into i from public.service_order_items where id = q.service_order_item_id;

  return coalesce((
    select jsonb_agg(jsonb_build_object('option_id', op.id, 'duration_minutes', op.duration_minutes,
                                        'price', p.price, 'extra', p.price - i.unit_price)
                     order by op.duration_minutes)
      from public.branch_service_options op
      join public.branch_services bs on bs.id = op.branch_service_id
      cross join lateral private.option_price_at(op.id, coalesce(q.started_at, now())) p
     where bs.branch_id = q.branch_id and bs.service_id = i.service_id and op.is_active
       and op.duration_minutes > i.duration_minutes and p.id is not null
  ), '[]'::jsonb);
end;
$$;
revoke all on function public.queue_add_time_options(uuid) from public, anon;
grant execute on function public.queue_add_time_options(uuid) to authenticated;

create or replace function public.queue_add_time(p_queue_id uuid, p_option_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  q        public.queue_items;
  f        public.queue_items;
  i        public.service_order_items;
  iv       public.invoices;
  pr       public.service_price_histories;
  v_mins   integer;
  v_delta  interval;
begin
  select * into q from public.queue_items where id = p_queue_id for update;
  if q.id is null then
    raise exception 'ไม่พบคิว' using errcode = 'no_data_found';
  end if;
  perform private.require_branch_access(q.branch_id);
  if q.status <> 'IN_SERVICE' then
    raise exception 'ต่อเวลาได้เฉพาะคิวที่กำลังให้บริการ' using errcode = 'check_violation';
  end if;
  select * into i from public.service_order_items where id = q.service_order_item_id for update;

  select op.duration_minutes into v_mins
    from public.branch_service_options op
    join public.branch_services bs on bs.id = op.branch_service_id
   where op.id = p_option_id and bs.branch_id = q.branch_id and bs.service_id = i.service_id and op.is_active;
  -- กดซ้ำด้วยเวลาเดิมจะตกเงื่อนไขนี้ (ไม่บวกซ้ำ)
  if v_mins is null or v_mins <= i.duration_minutes then
    raise exception 'กรุณาเลือกเวลาที่นานกว่าเดิมของบริการเดียวกัน' using errcode = 'invalid_parameter_value';
  end if;
  pr := private.option_price_at(p_option_id, coalesce(q.started_at, now()));
  if pr.id is null then
    raise exception 'ยังไม่ได้ตั้งราคาของระยะเวลานี้' using errcode = 'check_violation';
  end if;
  v_delta := make_interval(mins => v_mins - i.duration_minutes);

  select inv.* into iv from public.invoice_items l join public.invoices inv on inv.id = l.invoice_id
   where l.service_order_item_id = i.id and inv.status <> 'VOID' limit 1;
  if iv.id is not null then
    select * into iv from public.invoices where id = iv.id for update;
    if iv.paid_amount > 0 then
      raise exception 'บิลนี้รับเงินแล้ว ต่อเวลาไม่ได้ ให้ใช้ "เพิ่มบริการ" แทน' using errcode = 'check_violation';
    end if;
    update public.invoices
       set status = 'VOID', voided_at = now(), voided_by = auth.uid(), void_reason = 'ต่อเวลา: ออกบิลใหม่'
     where id = iv.id;
  end if;

  -- เลื่อนรายการที่เพิ่มต่อคิวไว้ก่อน แล้วค่อยยืดรายการเดิม (ตรวจ capacity — เตียงไม่พอจะ error)
  for f in select * from public.queue_items
            where follows_queue_id = q.id and status in ('WAITING', 'CALLED', 'ACCEPTED') for update loop
    update public.resource_allocations set starts_at = starts_at + v_delta, ends_at = ends_at + v_delta
     where service_order_item_id = f.service_order_item_id and status <> 'RELEASED';
    update public.queue_items set planned_starts_at = planned_starts_at + v_delta, planned_ends_at = planned_ends_at + v_delta
     where id = f.id;
  end loop;
  update public.resource_allocations set ends_at = ends_at + v_delta
   where service_order_item_id = i.id and status <> 'RELEASED';
  update public.queue_items set planned_ends_at = planned_ends_at + v_delta where id = q.id;

  perform set_config('app.owner_edit', 'on', true);   -- อนุญาตแก้ Snapshot (ดู 088)
  update public.service_order_items
     set branch_service_option_id = p_option_id, duration_minutes = v_mins, unit_price = pr.price,
         therapist_fee = pr.therapist_fee, line_total = pr.price - discount_amount
   where id = i.id;
  perform set_config('app.owner_edit', 'off', true);

  return private.pos_order_view(i.service_order_id);
end;
$$;
revoke all on function public.queue_add_time(uuid, uuid) from public, anon;
grant execute on function public.queue_add_time(uuid, uuid) to authenticated;

-- (แทนที่ 022) queue_extend = "เพิ่มบริการ" (เปลี่ยนเฉพาะข้อความ)
create or replace function public.queue_extend(p_queue_id uuid, p_option_id uuid, p_idempotency_key text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  q        public.queue_items;
  i        public.service_order_items;
  o        public.service_orders;
  v_target uuid;
  v_prev   jsonb;
  v_start  timestamptz;
  v_date   date;
  v_item   uuid;
  v_result jsonb;
  v_hash   text := private.request_hash(jsonb_build_object('q', p_queue_id, 'o', p_option_id));
begin
  select * into q from public.queue_items where id = p_queue_id for update;
  if q.id is null then
    raise exception 'ไม่พบคิว' using errcode = 'no_data_found';
  end if;
  perform private.require_branch_access(q.branch_id);
  select * into i from public.service_order_items where id = q.service_order_item_id;
  select * into o from public.service_orders where id = i.service_order_id for update;

  v_prev := private.idempotency_begin('queue_extend', p_idempotency_key, v_hash);
  if v_prev is not null then
    return v_prev -> 'body';
  end if;

  if q.status <> 'IN_SERVICE' then
    raise exception 'เพิ่มบริการได้เฉพาะคิวที่กำลังให้บริการ' using errcode = 'check_violation';
  end if;
  if exists (select 1 from public.queue_items where follows_queue_id = q.id and status <> 'CANCELLED') then
    raise exception 'คิวนี้เพิ่มบริการต่อไว้แล้ว' using errcode = 'check_violation';
  end if;

  v_start := greatest(q.started_at + make_interval(mins => i.duration_minutes), now());
  update public.resource_allocations set ends_at = v_start
   where service_order_item_id = i.id and status <> 'RELEASED' and ends_at > v_start;
  v_date := private.reserve_walkin(q.branch_id, v_start, array[p_option_id]);
  if v_date <> o.business_date then
    raise exception 'เพิ่มบริการได้เฉพาะภายในวันทำการนี้' using errcode = 'check_violation';
  end if;

  v_target := private.order_for_new_items(o.id);
  v_item := private.add_order_item(v_target, p_option_id, v_start);
  update public.queue_items set follows_queue_id = q.id where service_order_item_id = v_item;
  perform private.refresh_order_status(v_target);

  v_result := private.pos_order_view(v_target);
  perform private.idempotency_complete('queue_extend', p_idempotency_key, 200, v_result);
  return v_result;
end;
$$;
