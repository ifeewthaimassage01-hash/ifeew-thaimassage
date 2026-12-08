-- =============================================================================
-- 090 — "เปลี่ยนเวลา" (เดิมชื่อต่อเวลา — เพิ่มหรือลดก็ได้) และ "เพิ่มบริการ" ใช้กับคิวที่รอเรียกได้ด้วย
--   เมื่อเริ่มนวดรายการเดิม ช่วงจองเตียงของรายการที่ต่อไว้ต้องเลื่อนตาม
--   ไม่เช่นนั้นลูกค้าคนเดียวจะกินเตียง 2 ที่ซ้อนกัน แล้วเรียกคิวไม่ได้ตอนเตียงเต็ม
-- =============================================================================

create or replace function private.waiting_followers(p_queue_id uuid)
returns table (queue_id uuid, depth integer)
language sql
stable
security definer
set search_path = ''
as $$
  with recursive chain as (
    select q.id, 1 as depth from public.queue_items q
     where q.follows_queue_id = p_queue_id and q.status in ('WAITING', 'CALLED', 'ACCEPTED')
    union all
    select q.id, c.depth + 1 from public.queue_items q join chain c on q.follows_queue_id = c.id
     where q.status in ('WAITING', 'CALLED', 'ACCEPTED') and c.depth < 20
  )
  select id, depth from chain;
$$;
revoke all on function private.waiting_followers(uuid) from public;

-- (แทนที่ 021) เริ่มบริการ: ย้ายช่วงจองมาเริ่มตอนนี้ และเลื่อนรายการที่ต่อไว้ไปต่อท้าย
create or replace function private.shift_item_allocations_to_now(p_item_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  i        public.service_order_items;
  v_queue  uuid;
  v_buffer integer;
  v_hint   text;
  f        record;
  v_start  timestamptz;
  v_has    boolean;
begin
  select * into i from public.service_order_items where id = p_item_id;
  select id into v_queue from public.queue_items where service_order_item_id = i.id;
  select booking_buffer_minutes into v_buffer from public.company_settings where company_id = i.company_id;
  v_has := exists (select 1 from private.waiting_followers(v_queue));
  begin
    -- รายการที่ต่อไว้: เลื่อนจากท้ายสุดก่อน (เวลาเริ่ม = ตอนนี้ + เวลาของรายการก่อนหน้าทั้งหมด)
    for f in
      select x.id, x.service_order_item_id, it.duration_minutes, w.depth,
             i.duration_minutes + coalesce((
               select sum(it2.duration_minutes) from private.waiting_followers(v_queue) w2
                 join public.queue_items x2 on x2.id = w2.queue_id
                 join public.service_order_items it2 on it2.id = x2.service_order_item_id
                where w2.depth < w.depth), 0) as offset_minutes
        from private.waiting_followers(v_queue) w
        join public.queue_items x on x.id = w.queue_id
        join public.service_order_items it on it.id = x.service_order_item_id
       order by w.depth desc
    loop
      v_start := now() + make_interval(mins => f.offset_minutes::integer);
      update public.resource_allocations
         set starts_at = v_start, ends_at = v_start + make_interval(mins => f.duration_minutes)
       where service_order_item_id = f.service_order_item_id and status <> 'RELEASED';
      update public.queue_items
         set planned_starts_at = v_start, planned_ends_at = v_start + make_interval(mins => f.duration_minutes)
       where id = f.id;
    end loop;

    update public.resource_allocations
       set status = 'IN_USE', expires_at = null, starts_at = now(),
           ends_at = now() + make_interval(mins => i.duration_minutes + case when v_has then 0 else v_buffer end)
     where service_order_item_id = i.id and status <> 'RELEASED';
  exception when sqlstate 'P0001' then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint = 'CAPACITY_FULL' then
      raise exception 'เตียง/อุปกรณ์ไม่ว่างพอที่จะเริ่มตอนนี้ (ช่วงถัดไปมีคิวจองไว้) กรุณารอหรือเปลี่ยนบริการ'
        using errcode = 'P0001', hint = 'CAPACITY_FULL';
    end if;
    raise;
  end;
end;
$$;
revoke all on function private.shift_item_allocations_to_now(uuid) from public;

-- (แทนที่ 089)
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
  if q.status not in ('WAITING', 'CALLED', 'ACCEPTED', 'IN_SERVICE') then
    raise exception 'เปลี่ยนเวลาได้เฉพาะคิวที่รอเรียกหรือกำลังให้บริการ' using errcode = 'check_violation';
  end if;
  select * into i from public.service_order_items where id = q.service_order_item_id for update;

  select op.duration_minutes into v_mins
    from public.branch_service_options op
    join public.branch_services bs on bs.id = op.branch_service_id
   where op.id = p_option_id and bs.branch_id = q.branch_id and bs.service_id = i.service_id and op.is_active;
  -- กดซ้ำด้วยเวลาเดิมจะตกเงื่อนไขนี้ (ไม่เปลี่ยนซ้ำ)
  if v_mins is null or v_mins = i.duration_minutes then
    raise exception 'กรุณาเลือกเวลาอื่นของบริการเดียวกัน' using errcode = 'invalid_parameter_value';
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
      raise exception 'บิลนี้รับเงินแล้ว เปลี่ยนเวลาไม่ได้ (เพิ่มเวลาให้ใช้ "เพิ่มบริการ" · ลดเวลาให้เจ้าของร้านแก้บริการหลังนวดเสร็จ)' using errcode = 'check_violation';
    end if;
    update public.invoices
       set status = 'VOID', voided_at = now(), voided_by = auth.uid(), void_reason = 'เปลี่ยนเวลา: ออกบิลใหม่'
     where id = iv.id;
  end if;

  -- รายการที่ต่อไว้เลื่อนตาม · ลำดับสำคัญต่อการตรวจเตียง: ยืดเวลา = เลื่อนตัวท้ายออกก่อน, ลดเวลา = หดรายการเดิมก่อน
  if v_mins < i.duration_minutes then
    update public.resource_allocations set ends_at = ends_at + v_delta
     where service_order_item_id = i.id and status <> 'RELEASED';
  end if;
  for f in select x.* from private.waiting_followers(q.id) w join public.queue_items x on x.id = w.queue_id
            order by case when v_mins > i.duration_minutes then -w.depth else w.depth end
            for update of x loop
    update public.resource_allocations set starts_at = starts_at + v_delta, ends_at = ends_at + v_delta
     where service_order_item_id = f.service_order_item_id and status <> 'RELEASED';
    update public.queue_items set planned_starts_at = planned_starts_at + v_delta, planned_ends_at = planned_ends_at + v_delta
     where id = f.id;
  end loop;
  if v_mins > i.duration_minutes then
    update public.resource_allocations set ends_at = ends_at + v_delta
     where service_order_item_id = i.id and status <> 'RELEASED';
  end if;
  update public.queue_items set planned_ends_at = planned_ends_at + v_delta where id = q.id;

  perform set_config('app.owner_edit', 'on', true);   -- อนุญาตแก้ Snapshot (ดู 088)
  update public.service_order_items
     set branch_service_option_id = p_option_id, duration_minutes = v_mins, unit_price = pr.price,
         therapist_fee = pr.therapist_fee, discount_amount = least(discount_amount, pr.price),
         line_total = pr.price - least(discount_amount, pr.price)
   where id = i.id;
  perform set_config('app.owner_edit', 'off', true);

  return private.pos_order_view(i.service_order_id);
end;
$$;

-- (แทนที่ 089) เพิ่มบริการ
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

  if q.status not in ('WAITING', 'CALLED', 'ACCEPTED', 'IN_SERVICE') then
    raise exception 'เพิ่มบริการได้เฉพาะคิวที่รอเรียกหรือกำลังให้บริการ' using errcode = 'check_violation';
  end if;
  if exists (select 1 from public.queue_items where follows_queue_id = q.id and status <> 'CANCELLED') then
    raise exception 'คิวนี้เพิ่มบริการต่อไว้แล้ว' using errcode = 'check_violation';
  end if;

  -- ยังไม่เริ่มนวด: รายการใหม่เริ่มหลังเวลานัดของรายการเดิม (หรือถ้าเลยนัดแล้ว นับจากตอนนี้)
  v_start := case when q.status = 'IN_SERVICE'
                  then greatest(q.started_at + make_interval(mins => i.duration_minutes), now())
                  else greatest(q.planned_ends_at, now() + make_interval(mins => i.duration_minutes)) end;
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

-- (แทนที่ 089) ตัวเลือกเวลา: ทั้งนานกว่าและสั้นกว่า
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
       and op.duration_minutes <> i.duration_minutes and p.id is not null
  ), '[]'::jsonb);
end;
$$;
