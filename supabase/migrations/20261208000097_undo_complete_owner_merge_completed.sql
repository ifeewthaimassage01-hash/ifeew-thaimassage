-- 097 — แก้ "รวมกับกลุ่มอื่น" ที่พังตั้งแต่ 088 + ย้อนจบบริการโดยเจ้าของร้าน + รวมกลุ่มที่นวดเสร็จ/บิลยังไม่จ่าย + รวมหลายกลุ่มพร้อมกัน
--   queue_undo_complete: พนักงานย้อนได้ใน 15 นาที (เหมือนเดิม) · เจ้าของร้านย้อนได้ตลอดวัน
--                        ทุกคนย้อนไม่ได้ถ้าบิลรับเงินแล้ว · บิลที่ยังไม่จ่ายถูกยกเลิก (ออกใหม่ตอนรับเงิน)
--   pos_merge_orders:    รวมได้ทั้งกลุ่มที่กำลังนวดและกลุ่มที่นวดเสร็จ · บิลที่ออกไว้แต่ยังไม่รับเงินถูกยกเลิก
--                        (ออกใหม่ตอนรับเงิน) · บิลที่รับเงินแล้วยังรวมไม่ได้ · ปลายทางกลับเป็น OPEN ถ้ามีงานค้าง
--   pos_merge_orders_many: รวมหลายกลุ่มเป็นกลุ่มเดียวใน transaction เดียว

-- guard ของรายการบริการ: migration 088 ทำให้ย้าย service_order_id ตอนรวมกลุ่มไม่ได้ (ลืมข้อยกเว้น app.merge_order)
--   คืนข้อยกเว้นนั้น โดยคงการแก้ราคา/ค่ามือของเจ้าของร้าน (app.owner_edit) ไว้เหมือน 088
create or replace function private.tg_service_order_items_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if (new.company_id, new.branch_id, new.booking_item_id, new.quantity)
     is distinct from
     (old.company_id, old.branch_id, old.booking_item_id, old.quantity)
     or (new.service_order_id <> old.service_order_id
         and coalesce(current_setting('app.merge_order', true), '') <> 'on')
     or (coalesce(current_setting('app.owner_edit', true), '') <> 'on' and
         (new.branch_service_option_id, new.service_id, new.service_name, new.service_name_en, new.duration_minutes,
          new.unit_price, new.therapist_fee, new.discount_amount, new.line_total)
         is distinct from
         (old.branch_service_option_id, old.service_id, old.service_name, old.service_name_en, old.duration_minutes,
          old.unit_price, old.therapist_fee, old.discount_amount, old.line_total)) then
    raise exception 'ห้ามแก้ Snapshot ของรายการบริการ' using errcode = 'check_violation';
  end if;
  if old.status = 'CANCELLED' and new.status <> 'CANCELLED' then
    raise exception 'รายการที่ยกเลิกแล้วกลับมาใช้ไม่ได้' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

create or replace function public.pos_merge_orders(p_source_order_id uuid, p_target_order_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  s     public.service_orders;
  t     public.service_orders;
  v_min integer;
  v_max integer;
begin
  if p_source_order_id = p_target_order_id then
    raise exception 'เลือกกลุ่มอื่นที่ไม่ใช่กลุ่มเดิม' using errcode = 'invalid_parameter_value';
  end if;
  -- ล็อกทั้งสองออเดอร์ตามลำดับ id กัน deadlock
  perform 1 from public.service_orders where id in (p_source_order_id, p_target_order_id) order by id for update;
  select * into s from public.service_orders where id = p_source_order_id;
  select * into t from public.service_orders where id = p_target_order_id;
  if s.id is null or t.id is null then
    raise exception 'ไม่พบออเดอร์' using errcode = 'no_data_found';
  end if;
  perform private.require_branch_access(s.branch_id);

  if s.branch_id <> t.branch_id or s.business_date <> t.business_date then
    raise exception 'รวมได้เฉพาะลูกค้าสาขาเดียวกันในวันเดียวกัน' using errcode = 'check_violation';
  end if;
  if s.status not in ('OPEN', 'COMPLETED') or t.status not in ('OPEN', 'COMPLETED') then
    raise exception 'รวมได้เฉพาะกลุ่มที่ยังไม่ถูกยกเลิก' using errcode = 'check_violation';
  end if;
  if s.booking_id is not null then
    raise exception 'คิวนี้มาจากการจอง (มีมัดจำผูกอยู่) ย้ายไม่ได้ — ให้ย้ายกลุ่มอื่นมารวมกับคิวนี้แทน'
      using errcode = 'check_violation';
  end if;
  -- บิลที่รับเงินแล้ว (หรือรับบางส่วน) รวมไม่ได้ · บิลที่ออกไว้แต่ยังไม่รับเงินถูกยกเลิก แล้วออกใหม่ตอนรับเงิน
  perform 1 from public.invoices where service_order_id in (s.id, t.id) and status <> 'VOID' for update;
  if exists (
    select 1 from public.invoices iv
     where iv.service_order_id in (s.id, t.id) and iv.status <> 'VOID'
       and (iv.status = 'PAID' or iv.paid_amount > 0
            or exists (select 1 from public.payments p where p.invoice_id = iv.id and p.status = 'SUCCESS'))
  ) then
    raise exception 'กลุ่มนี้รับเงินแล้ว รวมไม่ได้ (ให้ยกเลิกบิลก่อน)' using errcode = 'check_violation';
  end if;
  update public.invoices
     set status = 'VOID', voided_at = now(), voided_by = auth.uid(), void_reason = 'รวมกลุ่มคิว'
   where service_order_id in (s.id, t.id) and status <> 'VOID';

  select min(q.queue_number), max(q.queue_number) into v_min, v_max
    from public.service_order_items i join public.queue_items q on q.service_order_item_id = i.id
   where i.service_order_id = t.id;

  perform set_config('app.merge_order', 'on', true);
  update public.service_order_items set service_order_id = t.id where service_order_id = s.id;
  perform set_config('app.merge_order', 'off', true);

  if t.customer_id is null and s.customer_id is not null then
    update public.service_orders set customer_id = s.customer_id where id = t.id;
  end if;
  update public.service_orders
     set status = 'CANCELLED', cancelled_at = now(), cancelled_by = auth.uid(),
         cancel_reason = left(format('รวมกับกลุ่มคิว %s–%s', lpad(v_min::text, 3, '0'), lpad(v_max::text, 3, '0')), 500)
   where id = s.id;

  perform private.refresh_order_status(t.id);
  return private.pos_order_view(t.id);
end;
$$;

create or replace function public.pos_merge_orders_many(p_order_ids uuid[])
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_ids    uuid[];
  v_target uuid;
  v_id     uuid;
  v_branch uuid;
  v_result jsonb;
begin
  select coalesce(array_agg(distinct x), '{}') into v_ids from unnest(coalesce(p_order_ids, '{}')) x;
  if cardinality(v_ids) < 2 then
    raise exception 'เลือกอย่างน้อย 2 กลุ่มเพื่อรวม' using errcode = 'invalid_parameter_value';
  end if;
  if cardinality(v_ids) > 20 then
    raise exception 'รวมครั้งละไม่เกิน 20 กลุ่ม' using errcode = 'invalid_parameter_value';
  end if;
  if (select count(*) from public.service_orders where id = any (v_ids)) <> cardinality(v_ids) then
    raise exception 'ไม่พบออเดอร์' using errcode = 'no_data_found';
  end if;
  select branch_id into v_branch from public.service_orders where id = v_ids[1];
  perform private.require_branch_access(v_branch);

  -- ปลายทาง = กลุ่มที่มาจากการจอง (มัดจำผูกอยู่) ถ้ามี · ไม่งั้นกลุ่มที่เลขคิวต่ำสุด
  if (select count(*) from public.service_orders where id = any (v_ids) and booking_id is not null) > 1 then
    raise exception 'รวมกลุ่มที่มาจากการจองมากกว่า 1 กลุ่มไม่ได้' using errcode = 'check_violation';
  end if;
  select o.id into v_target
    from public.service_orders o
    left join lateral (
      select min(q.queue_number) as n
        from public.service_order_items i join public.queue_items q on q.service_order_item_id = i.id
       where i.service_order_id = o.id) m on true
   where o.id = any (v_ids)
   order by (o.booking_id is not null) desc, m.n nulls last, o.created_at
   limit 1;

  foreach v_id in array v_ids loop
    if v_id <> v_target then
      v_result := public.pos_merge_orders(v_id, v_target);
    end if;
  end loop;
  return v_result;
end;
$$;
revoke all on function public.pos_merge_orders_many(uuid[]) from public, anon;
grant execute on function public.pos_merge_orders_many(uuid[]) to authenticated;

create or replace function public.queue_undo_complete(p_queue_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  q        public.queue_items;
  i        public.service_order_items;
  a        public.service_assignments;
  r        record;
  v_buffer integer;
  v_end    timestamptz;
  v_hint   text;
begin
  select * into q from public.queue_items where id = p_queue_id for update;
  if q.id is null then
    raise exception 'ไม่พบคิว' using errcode = 'no_data_found';
  end if;
  perform private.require_branch_access(q.branch_id);
  select * into i from public.service_order_items where id = q.service_order_item_id;
  perform 1 from public.service_orders where id = i.service_order_id for update;

  if q.status <> 'COMPLETED' then
    raise exception 'คิวนี้ไม่ได้อยู่ในสถานะนวดเสร็จ' using errcode = 'check_violation';
  end if;
  -- พนักงานย้อนได้ภายใน 15 นาที · เจ้าของร้านย้อนได้ตลอดวัน (วันทำการเดียวกัน) ถ้ายังไม่รับเงิน
  if q.completed_at < now() - interval '15 minutes' then
    if not private.is_company_owner(q.company_id) then
      raise exception 'ย้อนการจบบริการได้ภายใน 15 นาทีเท่านั้น (เจ้าของร้านย้อนได้ตลอดวัน)' using errcode = 'check_violation';
    end if;
    if q.queue_date is distinct from (select business_date from private.branch_window_at(q.branch_id, now())) then
      raise exception 'ย้อนได้เฉพาะคิวของวันนี้' using errcode = 'check_violation';
    end if;
  end if;
  if exists (
    select 1 from public.invoice_items ii join public.invoices iv on iv.id = ii.invoice_id
     where ii.service_order_item_id = i.id and iv.status <> 'VOID'
       and (iv.status = 'PAID' or iv.paid_amount > 0
            or exists (select 1 from public.payments p where p.invoice_id = iv.id and p.status = 'SUCCESS'))
  ) then
    raise exception 'บิลนี้รับเงินแล้ว ย้อนไม่ได้ (ให้เจ้าของร้านยกเลิกบิลก่อน)' using errcode = 'check_violation';
  end if;
  -- บิลที่ออกไว้แต่ยังไม่รับเงิน: ยกเลิกให้ (ออกใหม่ตอนรับเงิน) · ไม่งั้น trigger ล็อกรายการที่ออกบิลแล้ว
  update public.invoices iv
     set status = 'VOID', voided_at = now(), voided_by = auth.uid(), void_reason = 'ย้อนจบบริการ'
   where iv.status <> 'VOID'
     and exists (select 1 from public.invoice_items ii where ii.invoice_id = iv.id and ii.service_order_item_id = i.id);
  if p_reason is null or char_length(trim(p_reason)) < 3 then
    raise exception 'กรุณาระบุเหตุผล' using errcode = 'invalid_parameter_value';
  end if;
  if exists (select 1 from public.queue_items
              where follows_queue_id = q.id and status not in ('WAITING', 'CANCELLED')) then
    raise exception 'รายการต่อเวลาเริ่มไปแล้ว ย้อนไม่ได้' using errcode = 'check_violation';
  end if;

  select * into a from public.service_assignments
   where queue_item_id = q.id and status = 'COMPLETED' and handover_reason is null
   order by completed_at desc limit 1 for update;
  if a.id is not null and exists (
    select 1 from public.service_assignments
     where employee_id = a.employee_id and status in ('ASSIGNED', 'ACCEPTED', 'IN_SERVICE')
  ) then
    raise exception 'หมอรับคิวอื่นไปแล้ว ย้อนไม่ได้' using errcode = 'check_violation';
  end if;

  perform set_config('app.audit_reason', trim(p_reason), true);

  -- จองเตียงกลับตามประเภทเดิมของรายการ
  select booking_buffer_minutes into v_buffer from public.company_settings where company_id = q.company_id;
  v_end := greatest(q.started_at + make_interval(mins => i.duration_minutes), now() + interval '5 minutes')
           + make_interval(mins => v_buffer);
  begin
    for r in
      select distinct on (resource_type_id) resource_type_id, quantity
        from public.resource_allocations
       where service_order_item_id = i.id
       order by resource_type_id, created_at desc
    loop
      insert into public.resource_allocations (company_id, branch_id, resource_type_id, service_order_item_id,
                                               quantity, starts_at, ends_at, status)
      values (q.company_id, q.branch_id, r.resource_type_id, i.id, r.quantity, now(), v_end, 'IN_USE');
    end loop;
  exception when sqlstate 'P0001' then
    get stacked diagnostics v_hint = pg_exception_hint;
    if v_hint = 'CAPACITY_FULL' then
      raise exception 'เตียง/อุปกรณ์ถูกใช้ต่อไปแล้ว ย้อนการจบบริการไม่ได้' using errcode = 'P0001', hint = 'CAPACITY_FULL';
    end if;
    raise;
  end;

  if a.id is not null then
    update public.service_assignments set status = 'IN_SERVICE', completed_at = null where id = a.id;
  end if;
  update public.queue_items set status = 'IN_SERVICE', completed_at = null, completed_by = null where id = q.id;
  perform private.refresh_order_status(i.service_order_id);
  return private.pos_order_view(i.service_order_id);
end;
$$;
