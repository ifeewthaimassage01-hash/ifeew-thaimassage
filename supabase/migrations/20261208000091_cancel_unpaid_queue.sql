-- 091 — ยกเลิกคิวได้ทุกช่วงที่ยังไม่รับเงิน: รอเรียก, กำลังนวด, รอชำระเงิน
--   สิทธิ์เท่าการยกเลิกบิลที่ยังไม่รับเงิน (พนักงานของสาขา) · บันทึก audit
--   ยกเลิกแล้ว: ไม่ต้องเก็บเงินรายการนั้น และไม่มีค่ามือ (ค่ามือคิดจากคิว COMPLETED ที่บิล PAID)
--   queue_cancel / guard เดิมมาจาก 020, 021 และ 087

create or replace function private.tg_queue_items_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.company_id <> old.company_id or new.branch_id <> old.branch_id
     or new.service_order_item_id <> old.service_order_item_id
     or new.queue_date <> old.queue_date or new.queue_number <> old.queue_number
     or (old.follows_queue_id is not null and new.follows_queue_id is distinct from old.follows_queue_id) then
    raise exception 'ห้ามแก้เลขคิว/รายการของคิว' using errcode = 'check_violation';
  end if;
  if new.status <> old.status and not (
       (old.status = 'WAITING' and new.status in ('CALLED', 'CANCELLED'))
    or (old.status = 'CALLED' and new.status in ('ACCEPTED', 'CANCELLED'))
    or (old.status = 'ACCEPTED' and new.status in ('IN_SERVICE', 'CALLED', 'CANCELLED'))
    or (old.status = 'IN_SERVICE' and new.status in ('COMPLETED', 'ACCEPTED'))
    or (old.status = 'COMPLETED' and new.status = 'IN_SERVICE')
    or (old.status in ('IN_SERVICE', 'COMPLETED') and new.status = 'CANCELLED'
        and coalesce(current_setting('app.cancel_unpaid', true), '') = 'on')
  ) then
    raise exception 'เปลี่ยนสถานะคิวจาก % เป็น % ไม่ได้', old.status, new.status using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

create or replace function private.tg_service_assignments_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.company_id <> old.company_id or new.branch_id <> old.branch_id
     or new.queue_item_id <> old.queue_item_id or new.employee_id <> old.employee_id then
    raise exception 'ห้ามเปลี่ยนหมอ/คิวของการมอบหมาย (ให้ยกเลิกแล้วมอบหมายใหม่)' using errcode = 'check_violation';
  end if;
  if new.status <> old.status and not (
       (old.status = 'ASSIGNED' and new.status in ('ACCEPTED', 'CANCELLED'))
    or (old.status = 'ACCEPTED' and new.status in ('IN_SERVICE', 'CANCELLED'))
    or (old.status = 'IN_SERVICE' and new.status in ('COMPLETED', 'ACCEPTED'))
    or (old.status = 'COMPLETED' and new.status in ('IN_SERVICE', 'CANCELLED'))
    or (old.status = 'IN_SERVICE' and new.status = 'CANCELLED'
        and coalesce(current_setting('app.cancel_unpaid', true), '') = 'on')
  ) then
    raise exception 'เปลี่ยนสถานะการมอบหมายจาก % เป็น % ไม่ได้', old.status, new.status using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

create or replace function public.queue_cancel(p_queue_id uuid, p_reason text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  q  public.queue_items;
  i  public.service_order_items;
  o  public.service_orders;
  v_started boolean;
begin
  -- ลำดับล็อกเดียวกับ Function คิวอื่น: คิว → Order (กัน deadlock)
  select * into q from public.queue_items where id = p_queue_id for update;
  if q.id is null then
    raise exception 'ไม่พบคิว' using errcode = 'no_data_found';
  end if;
  perform private.require_branch_access(q.branch_id);
  select * into i from public.service_order_items where id = q.service_order_item_id;
  select * into o from public.service_orders where id = i.service_order_id for update;

  v_started := q.status in ('IN_SERVICE', 'COMPLETED');
  if q.status = 'CANCELLED' then
    raise exception 'คิวนี้ถูกยกเลิกแล้ว' using errcode = 'check_violation';
  end if;
  if p_reason is null or char_length(trim(p_reason)) < 3 then
    raise exception 'กรุณาระบุเหตุผล' using errcode = 'invalid_parameter_value';
  end if;
  if not v_started and o.booking_id is not null and not exists (
    select 1 from public.service_order_items x join public.queue_items y on y.service_order_item_id = x.id
     where x.service_order_id = o.id and x.id <> i.id and y.status <> 'CANCELLED'
  ) then
    raise exception 'ยกเลิกรายการสุดท้ายของการจองที่เช็กอินแล้วไม่ได้ (เปลี่ยนบริการโดยเพิ่มรายการใหม่ก่อน)'
      using errcode = 'check_violation';
  end if;

  perform set_config('app.audit_reason', trim(p_reason), true);

  -- เริ่มนวดแล้วหรือเสร็จแล้ว: ยกเลิกได้เฉพาะที่ยังไม่รับเงิน · บิลที่ออกไว้ถูกยกเลิก รายการที่เหลือออกบิลใหม่ตอนรับเงิน
  if v_started then
    perform 1 from public.invoices iv
     where iv.status <> 'VOID'
       and exists (select 1 from public.invoice_items ii where ii.invoice_id = iv.id and ii.service_order_item_id = i.id)
       for update;
    if exists (
      select 1 from public.invoice_items ii join public.invoices iv on iv.id = ii.invoice_id
       where ii.service_order_item_id = i.id and iv.status <> 'VOID'
         and (iv.status = 'PAID' or iv.paid_amount > 0
              or exists (select 1 from public.payments p where p.invoice_id = iv.id and p.status = 'SUCCESS'))
    ) then
      raise exception 'บิลนี้รับเงินแล้ว ยกเลิกคิวไม่ได้ (ให้เจ้าของร้านยกเลิกบิลก่อน)' using errcode = 'check_violation';
    end if;
    update public.tips set status = 'VOID', voided_at = now(), void_reason = 'ยกเลิกคิว'
     where status = 'RECORDED' and invoice_id in (
       select ii.invoice_id from public.invoice_items ii where ii.service_order_item_id = i.id);
    update public.invoices iv
       set status = 'VOID', voided_at = now(), voided_by = auth.uid(), void_reason = left('ยกเลิกคิว: ' || trim(p_reason), 500)
     where iv.status <> 'VOID'
       and exists (select 1 from public.invoice_items ii where ii.invoice_id = iv.id and ii.service_order_item_id = i.id);
  end if;
  update public.resource_allocations
     set status = 'RELEASED', released_at = now(), release_reason = 'ยกเลิกรายการ', expires_at = null
   where service_order_item_id = i.id and status <> 'RELEASED';
  perform set_config('app.cancel_unpaid', case when v_started then 'on' else 'off' end, true);
  update public.service_assignments
     set status = 'CANCELLED', completed_at = null, cancelled_at = now(), cancelled_by = auth.uid(), cancel_reason = left(trim(p_reason), 500)
   where queue_item_id = q.id and (status in ('ASSIGNED', 'ACCEPTED') or (v_started and status in ('IN_SERVICE', 'COMPLETED')));
  -- เวลาเริ่ม/จบเดิมยังดูย้อนหลังได้จาก audit log (constraint ของคิวที่ยกเลิกต้องว่าง)
  update public.queue_items
     set status = 'CANCELLED', started_at = null, completed_at = null, cancelled_at = now(), cancelled_by = auth.uid(), cancel_reason = left(trim(p_reason), 500)
   where id = q.id;
  perform set_config('app.cancel_unpaid', 'off', true);
  update public.service_order_items
     set status = 'CANCELLED', cancelled_at = now(), cancelled_by = auth.uid(), cancel_reason = left(trim(p_reason), 500)
   where id = i.id;

  if not exists (
    select 1 from public.service_order_items x join public.queue_items y on y.service_order_item_id = x.id
     where x.service_order_id = o.id and y.status <> 'CANCELLED'
  ) then
    update public.service_orders set cancel_reason = left(trim(p_reason), 500) where id = o.id;
    -- Order ที่ปิดเป็น COMPLETED แล้วแต่ยกเลิกครบทุกรายการ → CANCELLED (flag เดียวกับยกเลิกบิล, 054)
    if v_started then
      perform set_config('app.void_order', 'on', true);
      update public.service_orders set status = 'CANCELLED', cancelled_at = now(), cancelled_by = auth.uid()
       where id = o.id and status = 'COMPLETED';
      perform set_config('app.void_order', 'off', true);
    end if;
  end if;
  perform private.refresh_order_status(o.id);
  return private.pos_order_view(o.id);
end;
$$;
