-- =============================================================================
-- 088 — เจ้าของร้านแก้ "บริการ" ของคิวที่นวดเสร็จแล้ว
--   * ราคา/ค่ามือ = ที่มีผล ณ เวลานวด
--   * บิลที่ออกแล้วแก้ยอดไม่ได้ → Void ใบเดิม ออกใบใหม่ (เลขใหม่) · ส่วนลดคงจำนวนบาทเดิม (ไม่เกินราคาใหม่)
--   * บิลจ่ายแล้ว: ยอดรับเปลี่ยนตามราคาใหม่ วันเดิม วิธีรับเดิม · ถ้ายอดเงินเปลี่ยนต้องยืนยันว่าเก็บเพิ่ม/คืนแล้ว
--   * ค่ามือ: ใช้กลไกเดียวกับแก้หมอ (ยกเลิกการมอบหมายเดิม สร้างใหม่ → จ่ายแล้วหักคืน + ได้ยอดใหม่)
-- =============================================================================

alter table public.service_edit_logs drop constraint service_edit_logs_kind_check;
alter table public.service_edit_logs
  add constraint service_edit_logs_kind_check check (kind in ('THERAPIST', 'PAYMENT_METHOD', 'SERVICE'));

-- (แทนที่ 020) Snapshot แก้ได้เฉพาะระหว่างฟังก์ชันแก้ของเจ้าของร้าน (app.owner_edit)
create or replace function private.tg_service_order_items_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if (new.company_id, new.branch_id, new.service_order_id, new.booking_item_id, new.quantity)
     is distinct from
     (old.company_id, old.branch_id, old.service_order_id, old.booking_item_id, old.quantity)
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

-- (แทนที่ 023) ทิปย้ายไปบิลใหม่ได้ระหว่างฟังก์ชันแก้ของเจ้าของร้าน (ยอด/หมอ/วิธีรับไม่เปลี่ยน)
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
         and (new.invoice_id, new.payment_id) is distinct from (old.invoice_id, old.payment_id)) then
    raise exception 'ห้ามแก้ทิป (ใช้ Void)' using errcode = 'check_violation';
  end if;
  if old.status <> 'RECORDED' and (new.status <> old.status or new.commission_payout_id is distinct from old.commission_payout_id) then
    raise exception 'ทิปนี้จ่ายหรือยกเลิกแล้ว' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

-- ยอดรับที่จะเปลี่ยนเมื่อยอดบิลเปลี่ยนเป็น p_new_total (บวก = ต้องเก็บเพิ่ม, ลบ = ต้องคืน)
create or replace function private.paid_change(p_status text, p_paid numeric, p_new_total numeric)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select case when p_status = 'PAID' then p_new_total - p_paid
              when p_paid > p_new_total then p_new_total - p_paid
              else 0 end;
$$;
revoke all on function private.paid_change(text, numeric, numeric) from public;

create or replace function public.owner_queue_service_options(p_queue_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  q   public.queue_items;
  i   public.service_order_items;
  iv  public.invoices;
  ii  public.invoice_items;
begin
  select * into q from public.queue_items where id = p_queue_id;
  if q.id is null then
    raise exception 'ไม่พบคิว' using errcode = 'no_data_found';
  end if;
  if not private.is_company_owner(q.company_id) then
    raise exception 'เฉพาะเจ้าของร้านเท่านั้น' using errcode = 'insufficient_privilege';
  end if;
  select * into i from public.service_order_items where id = q.service_order_item_id;
  select x.* into iv from public.invoice_items l join public.invoices x on x.id = l.invoice_id
   where l.service_order_item_id = i.id and x.status not in ('DRAFT', 'VOID') limit 1;
  select * into ii from public.invoice_items where invoice_id = iv.id and service_order_item_id = i.id;

  return jsonb_build_object(
    'current_option_id', i.branch_service_option_id,
    'options', coalesce((
      select jsonb_agg(jsonb_build_object(
        'option_id', op.id, 'name', sv.name, 'duration_minutes', op.duration_minutes, 'price', p.price,
        'paid_change', case when iv.id is null then 0 else private.paid_change(iv.status, iv.paid_amount,
          iv.total - ii.line_total + p.price - least(ii.discount_amount, p.price)) end)
        order by sv.name, op.duration_minutes)
        from public.branch_service_options op
        join public.branch_services bs on bs.id = op.branch_service_id
        join public.services sv on sv.id = bs.service_id
        cross join lateral private.option_price_at(op.id, coalesce(q.started_at, q.planned_starts_at)) p
       where bs.branch_id = q.branch_id and op.is_active and op.id <> i.branch_service_option_id and p.id is not null
    ), '[]'::jsonb));
end;
$$;
revoke all on function public.owner_queue_service_options(uuid) from public, anon;
grant execute on function public.owner_queue_service_options(uuid) to authenticated;

create or replace function public.owner_edit_queue_service(
  p_queue_id         uuid,
  p_option_id        uuid,
  p_money_confirmed  boolean,
  p_reason           text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  q           public.queue_items;
  i           public.service_order_items;
  x           record;
  pr          public.service_price_histories;
  iv          public.invoices;
  ii          public.invoice_items;
  a           public.service_assignments;
  c           public.commissions;
  p           public.payments;
  v_reason    text := trim(coalesce(p_reason, ''));
  v_discount  numeric(12,2);
  v_total     numeric(12,2);
  v_change    numeric(12,2) := 0;
  v_left      numeric(12,2);
  v_cut       numeric(12,2);
  v_new       uuid;
  v_pay       uuid;
  v_amounts   jsonb := '{}'::jsonb;
  v_from      text;
begin
  select * into q from public.queue_items where id = p_queue_id for update;
  if q.id is null then
    raise exception 'ไม่พบคิว' using errcode = 'no_data_found';
  end if;
  perform private.require_owner_step_up(q.company_id);
  if q.status <> 'COMPLETED' then
    raise exception 'แก้ได้เฉพาะคิวที่นวดเสร็จแล้ว' using errcode = 'check_violation';
  end if;
  perform private.assert_period_open(q.company_id, q.queue_date);
  if char_length(v_reason) not between 3 and 500 then
    raise exception 'กรุณาระบุเหตุผลอย่างน้อย 3 ตัวอักษร' using errcode = 'invalid_parameter_value';
  end if;
  if (select count(*) from public.service_assignments where queue_item_id = q.id and status <> 'CANCELLED') > 1
     or exists (select 1 from public.service_assignments where queue_item_id = q.id and handover_reason is not null) then
    raise exception 'คิวนี้มีการเปลี่ยนหมอกลางคัน ยังแก้บริการไม่ได้' using errcode = 'check_violation';
  end if;

  select * into i from public.service_order_items where id = q.service_order_item_id for update;
  select op.id, op.duration_minutes, sv.id as service_id, sv.name, sv.name_en into x
    from public.branch_service_options op
    join public.branch_services bs on bs.id = op.branch_service_id
    join public.services sv on sv.id = bs.service_id
   where op.id = p_option_id and bs.branch_id = q.branch_id and op.is_active;
  if x.id is null or x.id = i.branch_service_option_id then
    raise exception 'กรุณาเลือกบริการใหม่ของสาขานี้' using errcode = 'invalid_parameter_value';
  end if;
  pr := private.option_price_at(x.id, coalesce(q.started_at, q.planned_starts_at));
  if pr.id is null then
    raise exception 'บริการนี้ยังไม่มีราคาในวันที่นวด' using errcode = 'check_violation';
  end if;

  select inv.* into iv from public.invoice_items l join public.invoices inv on inv.id = l.invoice_id
   where l.service_order_item_id = i.id and inv.status <> 'VOID' limit 1;
  if iv.id is not null then
    select * into iv from public.invoices where id = iv.id for update;
    select * into ii from public.invoice_items where invoice_id = iv.id and service_order_item_id = i.id;
    if iv.refunded_amount > 0 then
      raise exception 'บิลนี้มีการคืนเงินแล้ว แก้บริการไม่ได้' using errcode = 'check_violation';
    end if;
    perform private.assert_period_open(iv.company_id, iv.business_date);
  end if;

  v_discount := least(coalesce(ii.discount_amount, i.discount_amount), pr.price);
  if iv.id is not null and iv.status <> 'DRAFT' then
    v_total := iv.total - ii.line_total + pr.price - v_discount;
    v_change := private.paid_change(iv.status, iv.paid_amount, v_total);
    if v_change <> 0 and not coalesce(p_money_confirmed, false) then
      raise exception 'กรุณายืนยันว่าเก็บเงินเพิ่ม/คืนเงินลูกค้าแล้ว' using errcode = 'invalid_parameter_value';
    end if;
  end if;

  v_from := format('%s %s นาที ฿%s', i.service_name, i.duration_minutes, trim_scale(i.unit_price));
  perform set_config('app.audit_reason', v_reason, true);
  perform set_config('app.owner_edit', 'on', true);

  -- ค่ามือเปลี่ยน: ยกเลิกการมอบหมายเดิมแล้วสร้างใหม่ (ค่ามือเดิมยกเลิก/หักคืน, sync สร้างยอดใหม่)
  select * into a from public.service_assignments where queue_item_id = q.id and status = 'COMPLETED' for update;
  if a.id is not null and a.employee_id is not null and pr.therapist_fee <> i.therapist_fee then
    for c in select * from public.commissions where service_assignment_id = a.id and status <> 'VOID' for update loop
      if c.status = 'ACCRUED' then
        update public.commissions set status = 'VOID', payout_id = null, void_reason = left('เจ้าของร้านแก้บริการ: ' || v_reason, 500)
         where id = c.id;
      elsif not exists (select 1 from public.commission_adjustments ca
                         where ca.commission_id = c.id and ca.source = 'VOID_REVERSAL') then
        insert into public.commission_adjustments (company_id, branch_id, employee_id, business_date, amount, source,
                                                   commission_id, reason)
        values (c.company_id, c.branch_id, c.employee_id, private.company_local_date(c.company_id), -c.amount,
                'VOID_REVERSAL', c.id, left('หักคืนค่ามือ (เจ้าของร้านแก้บริการ): ' || v_reason, 500));
      end if;
    end loop;
    update public.service_assignments
       set status = 'CANCELLED', completed_at = null, cancelled_at = now(), cancelled_by = auth.uid(),
           cancel_reason = left('เจ้าของร้านแก้บริการ: ' || v_reason, 500)
     where id = a.id;
    insert into public.service_assignments (company_id, branch_id, queue_item_id, employee_id, status,
                                            assigned_at, assigned_by, accepted_at, accepted_by, started_at, completed_at)
    values (q.company_id, q.branch_id, q.id, a.employee_id, 'COMPLETED',
            a.assigned_at, auth.uid(), a.accepted_at, auth.uid(), a.started_at, a.completed_at);
  end if;

  update public.service_order_items
     set branch_service_option_id = x.id, service_id = x.service_id, service_name = x.name, service_name_en = x.name_en,
         duration_minutes = x.duration_minutes, unit_price = pr.price, therapist_fee = pr.therapist_fee,
         discount_amount = least(discount_amount, pr.price), line_total = pr.price - least(discount_amount, pr.price)
   where id = i.id;

  if iv.id is not null then
    update public.invoices
       set status = 'VOID', voided_at = now(), voided_by = auth.uid(), void_reason = left('แก้บริการ: ' || v_reason, 500)
     where id = iv.id;
  end if;

  -- บิลร่าง: ยกเลิกพอ หน้าชำระเงินจะสร้างใหม่เอง
  if iv.id is not null and iv.status <> 'DRAFT' then
    insert into public.invoices (company_id, branch_id, service_order_id, customer_id, business_date)
    values (iv.company_id, iv.branch_id, iv.service_order_id, iv.customer_id, iv.business_date)
    returning id into v_new;
    insert into public.invoice_items (company_id, branch_id, invoice_id, service_order_item_id, description,
                                      duration_minutes, unit_price, discount_amount, discount_reason, line_total)
    select l.company_id, l.branch_id, v_new, l.service_order_item_id,
           case when l.id = ii.id then x.name else l.description end,
           case when l.id = ii.id then x.duration_minutes else l.duration_minutes end,
           case when l.id = ii.id then pr.price else l.unit_price end,
           case when l.id = ii.id then v_discount else l.discount_amount end,
           case when l.id = ii.id and v_discount = 0 then null else l.discount_reason end,
           case when l.id = ii.id then pr.price - v_discount else l.line_total end
      from public.invoice_items l where l.invoice_id = iv.id
     order by l.created_at, l.id;
    update public.invoices n
       set subtotal = s.sub, discount_total = s.disc, total = s.sub - s.disc, status = 'ISSUED',
           invoice_number = private.next_document_number(iv.company_id, iv.branch_id, 'INV', now()),
           issued_at = iv.issued_at, issued_by = iv.issued_by
      from (select sum(unit_price) as sub, sum(discount_amount) as disc
              from public.invoice_items where invoice_id = v_new) s
     where n.id = v_new;

    -- ยอดรับใหม่ของแต่ละรายการ: ส่วนเพิ่มลงรายการล่าสุด · ส่วนคืนตัดจากรายการล่าสุดย้อนไป (ไม่แตะมัดจำ)
    v_left := v_change;
    for p in select * from public.payments where invoice_id = iv.id and status = 'SUCCESS'
              order by (method = 'DEPOSIT'), received_at desc, id loop
      v_cut := 0;
      if p.method <> 'DEPOSIT' and v_left <> 0 then
        v_cut := case when v_left > 0 then v_left else greatest(v_left, -p.amount) end;
        v_left := v_left - v_cut;
      end if;
      v_amounts := v_amounts || jsonb_build_object(p.id::text, p.amount + v_cut);
    end loop;
    if v_left <> 0 then
      raise exception 'ปรับยอดรับอัตโนมัติไม่ได้ (บิลนี้ใช้เงินมัดจำ หรือไม่มีรายการรับเงินให้ปรับ)' using errcode = 'check_violation';
    end if;

    for p in select * from public.payments where invoice_id = iv.id and status = 'SUCCESS' order by received_at, id loop
      update public.payments
         set status = 'VOID', voided_at = now(), voided_by = auth.uid(), void_reason = left('แก้บริการ: ' || v_reason, 500)
       where id = p.id;
      v_pay := null;
      if (v_amounts ->> p.id::text)::numeric > 0 then
        insert into public.payments (company_id, branch_id, invoice_id, pos_session_id, method, amount, verification,
                                     slip_check_id, slip_trans_ref, manual_reason, booking_deposit_id, received_by, received_at)
        values (p.company_id, p.branch_id, v_new, p.pos_session_id, p.method, (v_amounts ->> p.id::text)::numeric,
                p.verification, p.slip_check_id, p.slip_trans_ref, p.manual_reason, p.booking_deposit_id,
                p.received_by, p.received_at)
        returning id into v_pay;
      end if;
      update public.tips set invoice_id = v_new, payment_id = v_pay where payment_id = p.id;
    end loop;
    update public.tips set invoice_id = v_new where invoice_id = iv.id;

    perform private.refresh_invoice(v_new);
    update public.invoices set paid_at = iv.paid_at where id = v_new and status = 'PAID' and iv.paid_at is not null;
    update public.service_edit_logs set invoice_id = v_new where invoice_id = iv.id;
  end if;

  perform set_config('app.owner_edit', 'off', true);
  insert into public.service_edit_logs (company_id, branch_id, queue_item_id, kind, from_label, to_label, reason, edited_by)
  values (q.company_id, q.branch_id, q.id, 'SERVICE', v_from,
          format('%s %s นาที ฿%s', x.name, x.duration_minutes, trim_scale(pr.price)), v_reason, auth.uid());

  perform private.sync_commissions(q.company_id);
end;
$$;
revoke all on function public.owner_edit_queue_service(uuid, uuid, boolean, text) from public, anon;
grant execute on function public.owner_edit_queue_service(uuid, uuid, boolean, text) to authenticated;

-- (แทนที่ 087) แก้วิธีรับเงิน: สลิปเดิมอาจผูกกับบิลใบก่อนหน้าของออเดอร์เดียวกัน (หลังแก้บริการ)
create or replace function public.owner_edit_payment_method(
  p_payment_id     uuid,
  p_method         text,
  p_slip_check_id  uuid,
  p_reason         text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  p         public.payments;
  iv        public.invoices;
  sc        public.payment_slip_checks;
  v_reason  text := trim(coalesce(p_reason, ''));
  v_slip    uuid;
  v_ref     text;
begin
  select * into p from public.payments where id = p_payment_id for update;
  if p.id is null then
    raise exception 'ไม่พบการรับเงิน' using errcode = 'no_data_found';
  end if;
  perform private.require_owner_step_up(p.company_id);
  select * into iv from public.invoices where id = p.invoice_id for update;
  if p.status <> 'SUCCESS' or p.method = 'DEPOSIT' or iv.status not in ('PAID', 'PARTIALLY_PAID') then
    raise exception 'รายการรับเงินนี้แก้ไม่ได้' using errcode = 'check_violation';
  end if;
  if iv.refunded_amount > 0 then
    raise exception 'บิลนี้มีการคืนเงินแล้ว แก้วิธีรับเงินไม่ได้' using errcode = 'check_violation';
  end if;
  perform private.assert_period_open(p.company_id,
    coalesce((select business_date from public.pos_sessions where id = p.pos_session_id), iv.business_date));
  if p_method is null or p_method not in ('CASH', 'BANK_TRANSFER', 'QR') or p_method = p.method then
    raise exception 'กรุณาเลือกวิธีรับเงินใหม่' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(v_reason) not between 3 and 500 then
    raise exception 'กรุณาระบุเหตุผลอย่างน้อย 3 ตัวอักษร' using errcode = 'invalid_parameter_value';
  end if;

  if p_method <> 'CASH' then
    -- โอน ↔ QR ใช้สลิปเดิมได้ · เงินสด → โอน/QR ต้องแนบสลิป
    v_slip := coalesce(p_slip_check_id, p.slip_check_id);
    select * into sc from public.payment_slip_checks where id = v_slip;
    if sc.id is null or sc.outcome = 'REJECTED' or not exists (
         select 1 from public.invoices x where x.id = sc.invoice_id and x.service_order_id = iv.service_order_id) then
      raise exception 'กรุณาแนบรูปสลิปของบิลนี้' using errcode = 'invalid_parameter_value';
    end if;
    v_ref := sc.slip_trans_ref;
    if exists (select 1 from public.payments x where x.id <> p.id and x.status = 'SUCCESS'
                 and (x.slip_check_id = sc.id or x.slip_trans_ref = v_ref)) then
      raise exception 'สลิปนี้ถูกใช้แล้ว' using errcode = 'check_violation';
    end if;
  end if;

  perform set_config('app.audit_reason', v_reason, true);
  update public.payments
     set status = 'VOID', voided_at = now(), voided_by = auth.uid(), void_reason = left('แก้วิธีรับเงิน: ' || v_reason, 500)
   where id = p.id;
  insert into public.payments (company_id, branch_id, invoice_id, pos_session_id, method, amount, verification,
                               slip_check_id, slip_trans_ref, manual_reason, received_by, received_at)
  values (p.company_id, p.branch_id, p.invoice_id, p.pos_session_id, p_method, p.amount,
          case when p_method <> 'CASH' then 'MANUAL' end, v_slip, v_ref,
          case when p_method <> 'CASH' then left('เจ้าของร้านแก้วิธีรับเงิน: ' || v_reason, 300) end,
          p.received_by, p.received_at);

  insert into public.service_edit_logs (company_id, branch_id, invoice_id, kind, from_label, to_label, reason, edited_by)
  values (p.company_id, p.branch_id, p.invoice_id, 'PAYMENT_METHOD',
          private.payment_method_label(p.method), private.payment_method_label(p_method), v_reason, auth.uid());
end;
$$;
revoke all on function public.owner_edit_payment_method(uuid, text, uuid, text) from public, anon;
grant execute on function public.owner_edit_payment_method(uuid, text, uuid, text) to authenticated;
