-- 098 — รวมกลุ่มที่มีคนจ่ายเงินแล้ว (เช่น คนแรกนวดเสร็จและจ่ายแล้ว คนที่ 2-3 กำลังนวด)
--   pos_merge_orders: บิลที่รับเงินแล้ว/มัดจำ ไม่ถูกบล็อกอีก — หลังรวม ออกบิลรวมของทั้งกลุ่ม แล้วย้ายรายการรับเงิน
--   และทิปของบิลเดิมไปเป็น "การชำระครั้งแรก" (บิลรวมเป็น PARTIALLY_PAID · ที่เหลือเก็บตอนจบบริการ) · บิลเดิมถูก VOID
--   ไม่ให้รวมถ้ามีการคืนเงินแล้ว หรือบิลที่จ่ายแล้วมีส่วนลด · ถ้ามีคิวที่ยังไม่เริ่มในกลุ่ม ออกบิลไม่ได้ (error เดิมของ pos_create_invoice)
--   payments.invoice_id เปลี่ยนได้เฉพาะใน transaction ที่ตั้ง app.merge_order = on (ยอด/วิธีรับ/สลิปห้ามแก้เหมือนเดิม)
--   ทิป: ย้าย invoice_id ได้ใน transaction เดียวกัน (guard 088 อนุญาตเฉพาะ app.owner_edit)

create or replace function private.tg_payments_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if (new.company_id, new.branch_id, new.pos_session_id, new.method, new.amount, new.verification,
      new.slip_check_id, new.slip_trans_ref, new.booking_deposit_id, new.received_by, new.received_at)
     is distinct from
     (old.company_id, old.branch_id, old.pos_session_id, old.method, old.amount, old.verification,
      old.slip_check_id, old.slip_trans_ref, old.booking_deposit_id, old.received_by, old.received_at)
     or (new.invoice_id <> old.invoice_id and coalesce(current_setting('app.merge_order', true), '') <> 'on') then
    raise exception 'ห้ามแก้การรับเงิน (ใช้ Void/Refund)' using errcode = 'check_violation';
  end if;
  if old.status = 'VOID' and new.status <> 'VOID' then
    raise exception 'การรับเงินที่ Void แล้วกลับมาใช้ไม่ได้' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

create or replace function private.tg_tips_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if (new.company_id, new.branch_id, new.employee_id, new.pos_session_id, new.method, new.amount)
     is distinct from
     (old.company_id, old.branch_id, old.employee_id, old.pos_session_id, old.method, old.amount)
     or (coalesce(current_setting('app.owner_edit', true), '') <> 'on'
         and coalesce(current_setting('app.merge_order', true), '') <> 'on'
         and (new.invoice_id, new.payment_id) is distinct from (old.invoice_id, old.payment_id)) then
    raise exception 'ห้ามแก้ทิป (ใช้ Void)' using errcode = 'check_violation';
  end if;
  if old.status <> 'RECORDED' and (new.status <> old.status or new.commission_payout_id is distinct from old.commission_payout_id) then
    raise exception 'ทิปนี้จ่ายหรือยกเลิกแล้ว' using errcode = 'check_violation';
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
  v_paid uuid[];
  v_new  uuid;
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
  -- บิลที่รับเงินแล้ว (หรือรับบางส่วน/มัดจำ): หลังรวมกลุ่ม ย้ายเงินไปเป็นการชำระครั้งแรกของบิลรวม
  -- บิลที่ออกไว้แต่ยังไม่รับเงิน: ยกเลิก แล้วออกใหม่ตอนรับเงิน
  perform 1 from public.invoices where service_order_id in (s.id, t.id) and status <> 'VOID' for update;
  select coalesce(array_agg(iv.id), '{}') into v_paid
    from public.invoices iv
   where iv.service_order_id in (s.id, t.id) and iv.status <> 'VOID'
     and (iv.status = 'PAID' or iv.paid_amount > 0
          or exists (select 1 from public.payments p where p.invoice_id = iv.id and p.status = 'SUCCESS'));
  if cardinality(v_paid) > 0 then
    if exists (select 1 from public.payment_refunds where invoice_id = any (v_paid)) then
      raise exception 'กลุ่มนี้มีการคืนเงินแล้ว รวมไม่ได้' using errcode = 'check_violation';
    end if;
    if exists (select 1 from public.invoices where id = any (v_paid) and discount_total > 0) then
      raise exception 'บิลที่รับเงินแล้วมีส่วนลด รวมกลุ่มไม่ได้ (ให้รับเงินส่วนที่เหลือแยก)' using errcode = 'check_violation';
    end if;
  end if;
  update public.invoices
     set status = 'VOID', voided_at = now(), voided_by = auth.uid(), void_reason = 'รวมกลุ่มคิว'
   where service_order_id in (s.id, t.id) and status <> 'VOID' and id <> all (v_paid);

  select min(q.queue_number), max(q.queue_number) into v_min, v_max
    from public.service_order_items i join public.queue_items q on q.service_order_item_id = i.id
   where i.service_order_id = t.id;

  perform set_config('app.merge_order', 'on', true);
  update public.service_order_items set service_order_id = t.id where service_order_id = s.id;
  perform set_config('app.merge_order', 'off', true);

  if t.customer_id is null and s.customer_id is not null then
    update public.service_orders set customer_id = s.customer_id where id = t.id;
  end if;
  -- ต้นทางอาจนวดเสร็จแล้ว (COMPLETED): ยกเลิกได้เฉพาะเมื่อตั้ง app.void_order (เหมือนตอน Void Invoice)
  perform set_config('app.void_order', 'on', true);
  update public.service_orders
     set status = 'CANCELLED', cancelled_at = now(), cancelled_by = auth.uid(),
         cancel_reason = left(format('รวมกับกลุ่มคิว %s–%s', lpad(v_min::text, 3, '0'), lpad(v_max::text, 3, '0')), 500)
   where id = s.id;
  perform set_config('app.void_order', 'off', true);

  perform private.refresh_order_status(t.id);

  -- ออกบิลรวมของทั้งกลุ่ม แล้วย้ายเงิน/ทิปที่รับไว้แล้วมาเป็นการชำระครั้งแรก (ที่เหลือเก็บตอนจบบริการ)
  if cardinality(v_paid) > 0 then
    update public.invoices
       set status = 'VOID', voided_at = now(), voided_by = auth.uid(),
           void_reason = 'รวมกลุ่มคิว (ย้ายเงินที่รับแล้วไปบิลรวม)'
     where id = any (v_paid);
    v_new := (public.pos_create_invoice(t.id) ->> 'invoice_id')::uuid;
    perform public.pos_issue_invoice(v_new);
    perform set_config('app.merge_order', 'on', true);
    update public.payments set invoice_id = v_new where invoice_id = any (v_paid);
    update public.tips set invoice_id = v_new where invoice_id = any (v_paid);
    perform set_config('app.merge_order', 'off', true);
    perform private.refresh_invoice(v_new);
  end if;
  return private.pos_order_view(t.id);
end;
$$;
