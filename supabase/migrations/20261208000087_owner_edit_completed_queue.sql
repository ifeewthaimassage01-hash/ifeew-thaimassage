-- =============================================================================
-- 087 — เจ้าของร้านแก้คิวที่นวดเสร็จแล้ว: หมอ และวิธีรับเงิน
--   * เจ้าของร้านเท่านั้น (require_owner_step_up — ตั้งแต่ 028 ตรวจแค่บทบาท ไม่ขอ Authenticator) + ต้องระบุเหตุผล · งวดบัญชีที่ล็อกแก้ไม่ได้
--   * ไม่แก้ทับรายการเดิม: การมอบหมาย/ทิป/การรับเงินเก่าถูกยกเลิกแล้วบันทึกใหม่
--   * ประวัติการแก้เก็บใน service_edit_logs
-- =============================================================================

create table public.service_edit_logs (
  id             uuid primary key default gen_random_uuid(),
  company_id     uuid not null references public.companies (id) on delete restrict,
  branch_id      uuid not null,
  queue_item_id  uuid,          -- แก้หมอ (ไม่ผูก FK: เป็นประวัติ)
  invoice_id     uuid,          -- แก้วิธีรับเงิน
  kind           text not null check (kind in ('THERAPIST', 'PAYMENT_METHOD')),
  from_label     text not null,
  to_label       text not null,
  reason         text not null check (char_length(reason) between 3 and 500),
  edited_by      uuid references public.profiles (id),
  edited_at      timestamptz not null default now()
);

comment on table public.service_edit_logs is 'ประวัติเจ้าของร้านแก้คิวที่จบแล้ว (หมอ / วิธีรับเงิน)';
create index service_edit_logs_queue_idx on public.service_edit_logs (queue_item_id);
create index service_edit_logs_invoice_idx on public.service_edit_logs (invoice_id);

alter table public.service_edit_logs enable row level security;
revoke all on public.service_edit_logs from anon, authenticated;
grant select on public.service_edit_logs to authenticated;
create policy service_edit_logs_owner_read on public.service_edit_logs
  for select to authenticated using (private.is_company_owner(company_id));

-- (แทนที่ 021) อนุญาต COMPLETED → CANCELLED สำหรับการแก้หมอย้อนหลัง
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
  ) then
    raise exception 'เปลี่ยนสถานะการมอบหมายจาก % เป็น % ไม่ได้', old.status, new.status using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

create or replace function private.payment_method_label(p_method text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case p_method when 'CASH' then 'เงินสด' when 'BANK_TRANSFER' then 'โอน' when 'QR' then 'QR' else 'มัดจำ' end;
$$;
revoke all on function private.payment_method_label(text) from public;

-- -----------------------------------------------------------------------------
-- ข้อมูลสำหรับหน้าต่างแก้ไข
-- -----------------------------------------------------------------------------
create or replace function public.owner_queue_edit_context(p_queue_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  q           public.queue_items;
  a           public.service_assignments;
  iv          public.invoices;
  v_handover  boolean;
begin
  select * into q from public.queue_items where id = p_queue_id;
  if q.id is null then
    raise exception 'ไม่พบคิว' using errcode = 'no_data_found';
  end if;
  if not private.is_company_owner(q.company_id) then
    raise exception 'เฉพาะเจ้าของร้านเท่านั้น' using errcode = 'insufficient_privilege';
  end if;

  select * into a from public.service_assignments
   where queue_item_id = q.id and status = 'COMPLETED'
   order by completed_at desc limit 1;
  v_handover := (select count(*) from public.service_assignments
                  where queue_item_id = q.id and status <> 'CANCELLED') > 1
             or exists (select 1 from public.service_assignments
                         where queue_item_id = q.id and handover_reason is not null);

  select i.* into iv from public.invoice_items ii join public.invoices i on i.id = ii.invoice_id
   where ii.service_order_item_id = q.service_order_item_id and i.status not in ('DRAFT', 'VOID')
   limit 1;

  return jsonb_build_object(
    'queue_id', q.id,
    'queue_status', q.status,
    'period_locked', private.period_locked(q.company_id, q.queue_date),
    'handover', v_handover,
    'employee_id', a.employee_id,
    'freelance_name', a.freelance_name,
    'has_fuel', exists (select 1 from public.expenses x where x.id = a.fuel_expense_id and x.status = 'RECORDED'),
    'fuel_setting', (select s.freelance_fuel_amount from public.company_settings s where s.company_id = q.company_id),
    'therapists', coalesce((
      select jsonb_agg(jsonb_build_object('employee_id', e.id, 'nickname', e.nickname) order by e.nickname)
        from public.employees e
       where e.company_id = q.company_id and e.status = 'ACTIVE'
         and private.is_active_staff_of_branch(e.user_id, q.branch_id)), '[]'::jsonb),
    'tip_unpaid', coalesce((select sum(t.amount) from public.tips t
                             where t.invoice_id = iv.id and t.employee_id = a.employee_id and t.status = 'RECORDED'), 0),
    'tip_paid', coalesce((select sum(t.amount) from public.tips t
                           where t.invoice_id = iv.id and t.employee_id = a.employee_id and t.status = 'PAID_OUT'), 0),
    'has_other_queues', exists (
      select 1 from public.invoice_items ii
        join public.queue_items q2 on q2.service_order_item_id = ii.service_order_item_id and q2.id <> q.id
        join public.service_assignments a2 on a2.queue_item_id = q2.id and a2.status <> 'CANCELLED'
       where ii.invoice_id = iv.id and a2.employee_id = a.employee_id),
    'invoice_id', iv.id,
    'refunded', coalesce(iv.refunded_amount, 0) > 0,
    'payments', coalesce((
      select jsonb_agg(jsonb_build_object(
        'payment_id', p.id, 'method', p.method, 'amount', p.amount, 'received_at', p.received_at,
        'period_locked', private.period_locked(p.company_id, coalesce(s.business_date, iv.business_date)))
        order by p.received_at)
        from public.payments p left join public.pos_sessions s on s.id = p.pos_session_id
       where p.invoice_id = iv.id and p.status = 'SUCCESS' and p.method <> 'DEPOSIT'), '[]'::jsonb),
    'history', coalesce((
      select jsonb_agg(jsonb_build_object(
        'kind', l.kind, 'from', l.from_label, 'to', l.to_label, 'reason', l.reason,
        'by', pr.display_name, 'at', l.edited_at) order by l.edited_at desc)
        from public.service_edit_logs l left join public.profiles pr on pr.id = l.edited_by
       where l.queue_item_id = q.id or l.invoice_id = iv.id), '[]'::jsonb)
  );
end;
$$;
revoke all on function public.owner_queue_edit_context(uuid) from public, anon;
grant execute on function public.owner_queue_edit_context(uuid) to authenticated;

-- -----------------------------------------------------------------------------
-- แก้หมอ (หมอประจำ ↔ หมอวิ่ง) ของคิวที่จบแล้ว
-- -----------------------------------------------------------------------------
create or replace function public.owner_edit_queue_therapist(
  p_queue_id        uuid,
  p_employee_id     uuid,
  p_freelance_name  text,
  p_with_fuel       boolean,
  p_move_tip        boolean,
  p_reason          text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  q            public.queue_items;
  a            public.service_assignments;
  c            public.commissions;
  fx           public.expenses;
  t            public.tips;
  v_name       text := nullif(trim(coalesce(p_freelance_name, '')), '');
  v_reason     text := trim(coalesce(p_reason, ''));
  v_fuel       boolean := coalesce(p_with_fuel, false);
  v_same       boolean;
  v_assignment uuid;
  v_invoice    uuid;
  v_move       boolean;
  v_amount     numeric(12,2);
  v_expense    uuid;
  v_session    uuid;
  v_from       text;
  v_to         text;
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
    raise exception 'คิวนี้มีการเปลี่ยนหมอกลางคัน ยังแก้หมอไม่ได้' using errcode = 'check_violation';
  end if;
  select * into a from public.service_assignments where queue_item_id = q.id and status = 'COMPLETED' for update;
  if a.id is null then
    raise exception 'คิวนี้ไม่มีหมอที่บันทึกไว้' using errcode = 'check_violation';
  end if;

  if (p_employee_id is null) = (v_name is null) then
    raise exception 'กรุณาเลือกหมอประจำ หรือกรอกชื่อหมอวิ่ง' using errcode = 'invalid_parameter_value';
  end if;
  if char_length(coalesce(v_name, '')) > 60 then
    raise exception 'ชื่อหมอวิ่งยาวเกินไป' using errcode = 'invalid_parameter_value';
  end if;
  if v_fuel and p_employee_id is not null then
    raise exception 'ค่าน้ำมันใช้ได้เฉพาะหมอวิ่ง' using errcode = 'invalid_parameter_value';
  end if;
  if p_employee_id is not null and p_employee_id is distinct from a.employee_id and not exists (
       select 1 from public.employees e
        where e.id = p_employee_id and e.company_id = q.company_id and e.status = 'ACTIVE'
          and private.is_active_staff_of_branch(e.user_id, q.branch_id)) then
    raise exception 'พนักงานคนนี้ไม่ได้ประจำสาขานี้ หรือไม่ได้อยู่ในสถานะใช้งาน' using errcode = 'check_violation';
  end if;

  select * into fx from public.expenses where id = a.fuel_expense_id and status = 'RECORDED' for update;
  v_same := a.employee_id is not distinct from p_employee_id and a.freelance_name is not distinct from v_name;
  if v_same and v_fuel = (fx.id is not null) then
    raise exception 'ไม่มีข้อมูลที่เปลี่ยน' using errcode = 'invalid_parameter_value';
  end if;

  v_from := coalesce((select nickname from public.employees where id = a.employee_id), a.freelance_name || ' (หมอวิ่ง)')
            || case when fx.id is not null then ' + ค่าน้ำมัน' else '' end;
  v_to := coalesce((select nickname from public.employees where id = p_employee_id), v_name || ' (หมอวิ่ง)')
          || case when v_fuel then ' + ค่าน้ำมัน' else '' end;
  perform set_config('app.audit_reason', v_reason, true);

  v_assignment := a.id;
  if not v_same then
    -- ค่ามือของคนเดิม: ยังไม่จ่าย = ยกเลิก · จ่ายแล้ว = หักคืนในรอบถัดไป
    for c in select * from public.commissions where service_assignment_id = a.id and status <> 'VOID' for update loop
      if c.status = 'ACCRUED' then
        update public.commissions set status = 'VOID', payout_id = null, void_reason = left('เจ้าของร้านแก้หมอ: ' || v_reason, 500)
         where id = c.id;
      elsif not exists (select 1 from public.commission_adjustments x
                         where x.commission_id = c.id and x.source = 'VOID_REVERSAL') then
        insert into public.commission_adjustments (company_id, branch_id, employee_id, business_date, amount, source,
                                                   commission_id, reason)
        values (c.company_id, c.branch_id, c.employee_id, private.company_local_date(c.company_id), -c.amount,
                'VOID_REVERSAL', c.id, left('หักคืนค่ามือ (เจ้าของร้านแก้หมอ): ' || v_reason, 500));
      end if;
    end loop;

    update public.service_assignments
       set status = 'CANCELLED', completed_at = null, cancelled_at = now(), cancelled_by = auth.uid(),
           cancel_reason = left('เจ้าของร้านแก้หมอ: ' || v_reason, 500)
     where id = a.id;
    insert into public.service_assignments (company_id, branch_id, queue_item_id, employee_id, freelance_name, status,
                                            assigned_at, assigned_by, accepted_at, accepted_by, started_at, completed_at)
    values (q.company_id, q.branch_id, q.id, p_employee_id, v_name, 'COMPLETED',
            a.assigned_at, auth.uid(), a.accepted_at, auth.uid(), a.started_at, a.completed_at)
    returning id into v_assignment;
  end if;

  -- ค่าน้ำมันหมอวิ่ง: คนเดิมและยังติ๊ก = คงรายการไว้ · นอกนั้นยกเลิกของเดิม แล้วบันทึกใหม่ถ้าติ๊ก
  if v_same and v_fuel and fx.id is not null then
    v_expense := fx.id;
  else
    if fx.id is not null then
      if exists (select 1 from public.pos_sessions where id = fx.pos_session_id and status = 'OPEN') then
        insert into public.pos_cash_movements (company_id, branch_id, pos_session_id, movement_type, category, amount, reason, expense_id)
        values (fx.company_id, fx.branch_id, fx.pos_session_id, 'CASH_IN', 'EXPENSE_REVERSAL', fx.amount,
                left('ยกเลิกค่าน้ำมัน: ' || v_reason, 500), fx.id);
      end if;
      update public.expenses
         set status = 'VOID', voided_at = now(), voided_by = auth.uid(), void_reason = left(v_reason, 500)
       where id = fx.id;
    end if;
    if v_fuel then
      v_amount := coalesce(fx.amount,
                    (select freelance_fuel_amount from public.company_settings where company_id = q.company_id), 0);
      if v_amount <= 0 then
        raise exception 'เจ้าของร้านยังไม่ได้ตั้งค่าน้ำมันหมอวิ่ง (เมนูตั้งค่าบริษัท)' using errcode = 'invalid_parameter_value';
      end if;
      select id into v_session from public.pos_sessions
       where branch_id = q.branch_id and business_date = q.queue_date order by opened_at desc limit 1;
      insert into public.expenses (company_id, branch_id, expense_scope, category, amount, note, photo_path, occurred_on,
                                   payment_source, pos_session_id, is_large, recorded_by)
      values (q.company_id, q.branch_id, 'BRANCH', 'FREELANCE_FUEL', v_amount,
              left(format('ค่าน้ำมันหมอวิ่ง: %s (คิว %s)', v_name, lpad(q.queue_number::text, 3, '0')), 500),
              null, q.queue_date, case when v_session is null then 'OTHER' else 'CASH_DRAWER' end, v_session,
              v_amount > (select large_expense_threshold from public.company_settings where company_id = q.company_id),
              auth.uid())
      returning id into v_expense;
      if v_session is not null then
        insert into public.pos_cash_movements (company_id, branch_id, pos_session_id, movement_type, category, amount, reason, expense_id)
        values (q.company_id, q.branch_id, v_session, 'CASH_OUT', 'EXPENSE', v_amount,
                left(format('ค่าน้ำมันหมอวิ่ง: %s', v_name), 500), v_expense);
      end if;
    end if;
  end if;
  update public.service_assignments set fuel_expense_id = v_expense where id = v_assignment;

  -- ทิปที่ยังไม่จ่ายออกย้ายตามหมอ (หมอวิ่งรับทิปในระบบไม่ได้ → ทิปอยู่กับคนเดิม)
  if not v_same and a.employee_id is not null and p_employee_id is not null then
    select i.id into v_invoice from public.invoice_items ii join public.invoices i on i.id = ii.invoice_id
     where ii.service_order_item_id = q.service_order_item_id and i.status not in ('DRAFT', 'VOID')
     limit 1;
    v_move := not exists (
        select 1 from public.invoice_items ii
          join public.queue_items q2 on q2.service_order_item_id = ii.service_order_item_id and q2.id <> q.id
          join public.service_assignments a2 on a2.queue_item_id = q2.id and a2.status <> 'CANCELLED'
         where ii.invoice_id = v_invoice and a2.employee_id = a.employee_id)
      or coalesce(p_move_tip, false);
    if v_move then
      for t in select * from public.tips
                where invoice_id = v_invoice and employee_id = a.employee_id and status = 'RECORDED' for update loop
        update public.tips set status = 'VOID', voided_at = now(), void_reason = left('ย้ายทิป: ' || v_reason, 500)
         where id = t.id;
        insert into public.tips (company_id, branch_id, invoice_id, payment_id, employee_id, pos_session_id, method, amount)
        values (t.company_id, t.branch_id, t.invoice_id, t.payment_id, p_employee_id, t.pos_session_id, t.method, t.amount);
      end loop;
    end if;
  end if;

  insert into public.service_edit_logs (company_id, branch_id, queue_item_id, kind, from_label, to_label, reason, edited_by)
  values (q.company_id, q.branch_id, q.id, 'THERAPIST', v_from, v_to, v_reason, auth.uid());

  perform private.sync_commissions(q.company_id);
  return public.owner_queue_edit_context(q.id);
end;
$$;
revoke all on function public.owner_edit_queue_therapist(uuid, uuid, text, boolean, boolean, text) from public, anon;
grant execute on function public.owner_edit_queue_therapist(uuid, uuid, text, boolean, boolean, text) to authenticated;

-- -----------------------------------------------------------------------------
-- แก้วิธีรับเงิน: Void รายการเดิม แล้วบันทึกใหม่ในกะ/เวลาเดิม (รายรับอยู่วันเดิม)
-- -----------------------------------------------------------------------------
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
    if sc.id is null or sc.invoice_id <> iv.id or sc.outcome = 'REJECTED' then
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

-- (แทนที่ 022) เจ้าของร้านแนบสลิปให้บิลที่จ่ายแล้วได้ (ใช้ตอนแก้เงินสด → โอน)
create or replace function public.pos_invoice_slip_context(p_invoice_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  iv public.invoices;
begin
  select * into iv from public.invoices where id = p_invoice_id;
  if iv.id is null then
    raise exception 'ไม่พบ Invoice' using errcode = 'no_data_found';
  end if;
  perform private.require_branch_access(iv.branch_id);
  if iv.status not in ('ISSUED', 'PARTIALLY_PAID')
     and not (iv.status = 'PAID' and private.is_company_owner(iv.company_id)) then
    raise exception 'Invoice นี้รับเงินไม่ได้' using errcode = 'check_violation';
  end if;
  return jsonb_build_object('invoice_id', iv.id, 'company_id', iv.company_id, 'branch_id', iv.branch_id,
                            'balance', iv.total - iv.paid_amount, 'user_id', auth.uid(),
                            'slipok_branch_id', (select slipok_branch_id from public.branch_payment_accounts
                                                  where branch_id = iv.branch_id and is_active));
end;
$$;

-- (แทนที่ 062) ล้างข้อมูลการใช้งาน: รวมประวัติการแก้
create or replace function public.owner_clear_transactions(p_company_id uuid, p_confirm text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.require_owner_step_up(p_company_id);

  if coalesce(trim(p_confirm), '') <> 'ล้างข้อมูล' then
    raise exception 'กรุณาพิมพ์คำว่า "ล้างข้อมูล" เพื่อยืนยัน' using errcode = 'invalid_parameter_value';
  end if;
  if (select count(*) from public.companies) <> 1 then
    raise exception 'ฐานข้อมูลนี้มีหลายบริษัท ล้างข้อมูลจากปุ่มนี้ไม่ได้' using errcode = 'check_violation';
  end if;

  alter table public.audit_logs disable trigger audit_logs_no_truncate;

  truncate table
    public.service_edit_logs,
    public.tips,
    public.payment_refunds,
    public.payments,
    public.payment_slip_checks,
    public.invoice_items,
    public.invoices,
    public.pos_cash_movements,
    public.pos_sessions,
    public.service_assignments,
    public.resource_allocations,
    public.queue_items,
    public.service_order_items,
    public.service_orders,
    public.booking_tracking_tokens,
    public.booking_deposits,
    public.booking_items,
    public.bookings,
    private.booking_line_recipients,
    private.push_outbox,
    public.expenses,
    public.branch_daily_closings,
    public.commission_payout_items,
    public.commission_payouts,
    public.commission_adjustments,
    public.commissions,
    public.guarantee_overrides,
    public.staff_attendances,
    public.employee_transfers,
    public.financial_periods,
    public.document_sequences,
    public.customer_data_requests,
    public.idempotency_keys,
    public.rate_limit_buckets,
    public.audit_logs
    restart identity;

  alter table public.audit_logs enable trigger audit_logs_no_truncate;

  perform private.write_audit('CLEAR_TRANSACTIONS', p_company_id, null, null, null, null, null,
                              'ล้างข้อมูลการใช้งานทั้งหมดจากหน้าตั้งค่าบริษัท');
end;
$$;

revoke all on function public.owner_clear_transactions(uuid, text) from public, anon;
grant execute on function public.owner_clear_transactions(uuid, text) to authenticated;
