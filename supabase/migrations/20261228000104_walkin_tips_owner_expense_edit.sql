-- 104 — ทิปให้หมอวิ่ง + เจ้าของร้านแก้รายจ่าย
--   1) ทิปหมอวิ่ง: หมอวิ่งไม่มีบัญชีพนักงาน → tips เก็บ freelance_name แทน employee_id (อย่างใดอย่างหนึ่ง)
--      จ่ายทิปหมอวิ่งด้วยปุ่มเดียวกับหมอประจำ (หมอวิ่งไม่มีรอบจ่าย จึงจ่ายได้ทั้งทิปเงินสดและโอน)
--   2) รายจ่าย: เจ้าของร้านแก้ได้ (จำนวน/หมายเหตุ/วันที่/รูป) · พนักงานยกเลิกเองไม่ได้ ได้แค่ส่งคำขอ
--   ฟังก์ชันที่แทนที่คัดมาจาก migration ล่าสุดของแต่ละตัว แก้เฉพาะส่วนที่เกี่ยว

-- -----------------------------------------------------------------------------
-- 1) ตาราง tips
-- -----------------------------------------------------------------------------
alter table public.tips alter column employee_id drop not null;
alter table public.tips
  add column freelance_name text check (freelance_name is null or char_length(trim(freelance_name)) between 1 and 60);
alter table public.tips
  add constraint tips_who_chk check ((employee_id is null) = (freelance_name is not null));
alter table public.tips drop constraint tips_paid_out_cash_chk;
alter table public.tips
  add constraint tips_paid_out_cash_chk
  check (status <> 'PAID_OUT' or method = 'CASH' or commission_payout_id is not null or employee_id is null);
comment on column public.tips.freelance_name is 'ทิปของหมอวิ่ง (กรอกชื่อ ไม่มีบัญชีพนักงาน) — employee_id เป็น NULL';

create or replace function private.tg_tips_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if (new.company_id, new.branch_id, new.employee_id, new.freelance_name, new.pos_session_id, new.method, new.amount)
     is distinct from
     (old.company_id, old.branch_id, old.employee_id, old.freelance_name, old.pos_session_id, old.method, old.amount)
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

create or replace function private.invoice_view(p_invoice_id uuid)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object(
    'invoice_id', iv.id,
    'service_order_id', iv.service_order_id,
    'invoice_number', iv.invoice_number,
    'receipt_number', iv.receipt_number,
    'status', iv.status,
    'business_date', iv.business_date,
    'customer_name', case when c.id is null then null else trim(c.first_name || ' ' || c.last_name) end,
    'subtotal', iv.subtotal,
    'discount_total', iv.discount_total,
    'total', iv.total,
    'paid_amount', iv.paid_amount,
    'refunded_amount', iv.refunded_amount,
    'balance', iv.total - iv.paid_amount,
    'issued_at', iv.issued_at,
    'paid_at', iv.paid_at,
    'void_reason', iv.void_reason,
    'max_staff_discount_percent', s.max_staff_discount_percent,
    'items', coalesce((
      select jsonb_agg(jsonb_build_object(
        'invoice_item_id', ii.id, 'description', ii.description, 'duration_minutes', ii.duration_minutes,
        'unit_price', ii.unit_price, 'discount_amount', ii.discount_amount, 'discount_reason', ii.discount_reason,
        'line_total', ii.line_total) order by ii.created_at, ii.id)
        from public.invoice_items ii where ii.invoice_id = iv.id), '[]'::jsonb),
    'payments', coalesce((
      select jsonb_agg(jsonb_build_object(
        'payment_id', p.id, 'method', p.method, 'amount', p.amount, 'status', p.status,
        'verification', p.verification, 'slip_path', sc.slip_path, 'slip_trans_ref', p.slip_trans_ref,
        'manual_reason', p.manual_reason, 'received_at', p.received_at, 'received_by_name', pr.display_name,
        'refunded', coalesce((select sum(r.amount) from public.payment_refunds r where r.payment_id = p.id), 0),
        'void_reason', p.void_reason) order by p.received_at)
        from public.payments p
        left join public.payment_slip_checks sc on sc.id = p.slip_check_id
        left join public.profiles pr on pr.id = p.received_by
       where p.invoice_id = iv.id), '[]'::jsonb),
    'tips', coalesce((
      select jsonb_agg(jsonb_build_object('tip_id', t.id, 'nickname', coalesce(e.nickname, t.freelance_name), 'method', t.method, 'amount', t.amount,
                                          'status', t.status) order by t.created_at)
        from public.tips t left join public.employees e on e.id = t.employee_id
       where t.invoice_id = iv.id), '[]'::jsonb),
    'deposit_available', (
      select d.amount from public.service_orders o
        join public.booking_deposits d on d.booking_id = o.booking_id and d.status = 'VERIFIED' and d.refund_status = 'NONE'
       where o.id = iv.service_order_id
         and not exists (select 1 from public.payments x where x.booking_deposit_id = d.id and x.status = 'SUCCESS'))
  )
  from public.invoices iv
  join public.company_settings s on s.company_id = iv.company_id
  left join public.customers c on c.id = iv.customer_id
  where iv.id = p_invoice_id;
$$;

-- หมอที่ทำงานในบิลนี้ (ตัวเลือกในช่องทิป): หมอประจำ = employee_id · หมอวิ่ง = freelance_name
create or replace function public.pos_invoice_therapists(p_invoice_id uuid)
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

  return coalesce((
    select jsonb_agg(jsonb_build_object('employee_id', x.employee_id, 'freelance_name', x.freelance_name,
                                        'nickname', x.nickname, 'services', x.services)
                     order by x.first_at, x.nickname)
      from (
        select a.employee_id, a.freelance_name, coalesce(e.nickname, a.freelance_name) as nickname,
               min(a.started_at) as first_at, string_agg(distinct ii.description, ', ') as services
          from public.invoice_items ii
          join public.queue_items q on q.service_order_item_id = ii.service_order_item_id
          join public.service_assignments a on a.queue_item_id = q.id and a.status <> 'CANCELLED'
          left join public.employees e on e.id = a.employee_id
         where ii.invoice_id = iv.id
         group by a.employee_id, a.freelance_name, e.nickname
      ) x
  ), '[]'::jsonb);
end;
$$;

create or replace function private.pos_record_payment_core_tips(
  p_invoice_id uuid, p_method text, p_amount numeric, p_slip_check_id uuid, p_manual_reason text,
  p_tips jsonb, p_idempotency_key text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  iv         public.invoices;
  sc         public.payment_slip_checks;
  v_session  uuid;
  v_prev     jsonb;
  v_payment  uuid;
  v_verify   text;
  v_tips     jsonb := coalesce(p_tips, '[]'::jsonb);
  v_tip      numeric(12,2);
  t          record;
  v_result   jsonb;
  v_hash     text := private.request_hash(jsonb_build_object(
                       'i', p_invoice_id, 'm', p_method, 'a', p_amount, 's', p_slip_check_id, 't', p_tips));
begin
  select * into iv from public.invoices where id = p_invoice_id for update;
  if iv.id is null then
    raise exception 'ไม่พบ Invoice' using errcode = 'no_data_found';
  end if;
  perform private.require_branch_access(iv.branch_id);

  v_prev := private.idempotency_begin('pos_record_payment', p_idempotency_key, v_hash);
  if v_prev is not null then
    return v_prev -> 'body';
  end if;

  if iv.status not in ('ISSUED', 'PARTIALLY_PAID') then
    raise exception 'Invoice นี้รับเงินไม่ได้ (ต้องออก Invoice ก่อน หรือจ่ายครบแล้ว)' using errcode = 'check_violation';
  end if;
  if p_method not in ('CASH', 'BANK_TRANSFER', 'QR') then
    raise exception 'ช่องทางชำระไม่ถูกต้อง' using errcode = 'invalid_parameter_value';
  end if;
  if p_amount is null or p_amount <= 0 or round(p_amount, 2) > iv.total - iv.paid_amount then
    raise exception 'ยอดรับต้องมากกว่า 0 และไม่เกินยอดค้าง % บาท', iv.total - iv.paid_amount
      using errcode = 'invalid_parameter_value';
  end if;

  -- ตรวจรายการทิป: [{employee_id | freelance_name, amount}] · ระบุอย่างใดอย่างหนึ่ง · หมอไม่ซ้ำ · ยอดมากกว่า 0
  if jsonb_typeof(v_tips) <> 'array' or jsonb_array_length(v_tips) > 20 then
    raise exception 'รายการทิปไม่ถูกต้อง' using errcode = 'invalid_parameter_value';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_tips) x
     where ((x ->> 'employee_id') is null) = ((x ->> 'freelance_name') is null)
        or ((x ->> 'employee_id') is not null and (x ->> 'employee_id') !~ '^[0-9a-fA-F-]{36}$')
        or coalesce((x ->> 'amount')::numeric, 0) <= 0
  ) then
    raise exception 'กรุณาเลือกหมอและใส่ยอดทิปให้ถูกต้อง' using errcode = 'invalid_parameter_value';
  end if;
  if (select count(*) from jsonb_array_elements(v_tips))
     <> (select count(distinct (x ->> 'employee_id', x ->> 'freelance_name')) from jsonb_array_elements(v_tips) x) then
    raise exception 'หมอคนเดียวกันใส่ทิปได้ครั้งเดียวต่อการรับเงิน' using errcode = 'invalid_parameter_value';
  end if;
  if exists (
    select 1 from jsonb_array_elements(v_tips) x
     where (x ->> 'employee_id') is not null and not exists (
       select 1 from public.employees e
        where e.id = (x ->> 'employee_id')::uuid and e.company_id = iv.company_id
          and private.is_active_staff_of_branch(e.user_id, iv.branch_id))
  ) then
    raise exception 'หมอที่ได้รับทิปไม่ได้อยู่สาขานี้' using errcode = 'invalid_parameter_value';
  end if;
  -- หมอวิ่งไม่มีทะเบียน: ต้องเป็นชื่อที่ทำงานในบิลนี้จริง
  if exists (
    select 1 from jsonb_array_elements(v_tips) x
     where (x ->> 'freelance_name') is not null and not exists (
       select 1 from public.invoice_items ii
         join public.queue_items q on q.service_order_item_id = ii.service_order_item_id
         join public.service_assignments a on a.queue_item_id = q.id and a.status <> 'CANCELLED'
        where ii.invoice_id = iv.id and a.freelance_name = x ->> 'freelance_name')
  ) then
    raise exception 'หมอวิ่งคนนี้ไม่ได้ทำงานในบิลนี้' using errcode = 'invalid_parameter_value';
  end if;
  select coalesce(sum(round((x ->> 'amount')::numeric, 2)), 0) into v_tip from jsonb_array_elements(v_tips) x;

  v_session := private.require_open_session(iv.branch_id);

  if p_method in ('BANK_TRANSFER', 'QR') then
    select * into sc from public.payment_slip_checks where id = p_slip_check_id;
    if sc.id is null or sc.invoice_id <> iv.id then
      raise exception 'กรุณาถ่ายรูปสลิปของ Invoice นี้' using errcode = 'invalid_parameter_value';
    end if;
    if sc.outcome = 'REJECTED' then
      raise exception 'สลิปนี้ไม่ผ่านการตรวจ: %', coalesce(sc.provider_message, '-') using errcode = 'check_violation';
    end if;
    if sc.slip_trans_ref is not null and (
         exists (select 1 from public.payments where slip_trans_ref = sc.slip_trans_ref and status = 'SUCCESS')
      or exists (select 1 from public.booking_deposits where slip_trans_ref = sc.slip_trans_ref and status <> 'REJECTED')
    ) then
      raise exception 'สลิปนี้ถูกใช้แล้ว' using errcode = 'check_violation';
    end if;
    if sc.outcome = 'VERIFIED' then
      if sc.slip_amount is distinct from round(p_amount, 2) + v_tip then
        raise exception 'ยอดในสลิป (% บาท) ไม่ตรงกับยอดรับรวมทิป', sc.slip_amount using errcode = 'check_violation';
      end if;
      v_verify := 'AUTO';
    else
      if p_manual_reason is null or char_length(trim(p_manual_reason)) < 3 then
        raise exception 'ตรวจสลิปอัตโนมัติไม่ได้ กรุณาตรวจยอดเข้าบัญชีแล้วระบุเหตุผลเพื่อยืนยันเอง'
          using errcode = 'invalid_parameter_value', hint = 'MANUAL_REQUIRED';
      end if;
      v_verify := 'MANUAL';
    end if;
  elsif p_slip_check_id is not null then
    raise exception 'รับเงินสดไม่ต้องแนบสลิป' using errcode = 'invalid_parameter_value';
  end if;

  insert into public.payments (company_id, branch_id, invoice_id, pos_session_id, method, amount, verification,
                               slip_check_id, slip_trans_ref, manual_reason, received_by)
  values (iv.company_id, iv.branch_id, iv.id, v_session, p_method, round(p_amount, 2), v_verify,
          case when p_method = 'CASH' then null else sc.id end, sc.slip_trans_ref,
          case when v_verify = 'MANUAL' then left(trim(p_manual_reason), 300) end, auth.uid())
  returning id into v_payment;

  for t in select (x ->> 'employee_id')::uuid as employee_id, x ->> 'freelance_name' as freelance_name, round((x ->> 'amount')::numeric, 2) as amount
             from jsonb_array_elements(v_tips) x
  loop
    insert into public.tips (company_id, branch_id, invoice_id, payment_id, employee_id, freelance_name, pos_session_id, method, amount)
    values (iv.company_id, iv.branch_id, iv.id, v_payment, t.employee_id, t.freelance_name, v_session, p_method, t.amount);
  end loop;

  perform private.refresh_invoice(iv.id);
  v_result := private.invoice_view(iv.id);
  perform private.idempotency_complete('pos_record_payment', p_idempotency_key, 200, v_result);
  return v_result;
end;
$$;

-- จ่ายทิปที่ยังไม่จ่ายทั้งหมดของหมอวิ่งคนนั้นในสาขา (ทั้งเงินสดและโอน — หมอวิ่งไม่มีรอบจ่าย)
create or replace function public.pos_pay_out_walkin_tips(p_branch_id uuid, p_freelance_name text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_session  uuid;
  v_company  uuid;
  v_total    numeric(12,2);
  v_count    integer;
  v_move     uuid;
begin
  perform private.require_branch_access(p_branch_id);
  v_session := private.require_open_session(p_branch_id);
  select company_id into v_company from public.branches where id = p_branch_id;

  perform 1 from public.tips
   where branch_id = p_branch_id and freelance_name = p_freelance_name and status = 'RECORDED' for update;
  select coalesce(sum(amount), 0), count(*) into v_total, v_count from public.tips
   where branch_id = p_branch_id and freelance_name = p_freelance_name and status = 'RECORDED';
  if v_count = 0 then
    raise exception 'ไม่มีทิปที่ต้องจ่าย' using errcode = 'check_violation';
  end if;

  insert into public.pos_cash_movements (company_id, branch_id, pos_session_id, movement_type, category, amount, reason)
  values (v_company, p_branch_id, v_session, 'CASH_OUT', 'TIP_PAYOUT', v_total,
          'จ่ายทิปให้หมอวิ่ง ' || p_freelance_name)
  returning id into v_move;
  update public.tips
     set status = 'PAID_OUT', paid_out_at = now(), paid_out_by = auth.uid(), payout_movement_id = v_move
   where branch_id = p_branch_id and freelance_name = p_freelance_name and status = 'RECORDED';

  return jsonb_build_object('amount', v_total, 'count', v_count, 'movement_id', v_move);
end;
$$;
revoke all on function public.pos_pay_out_walkin_tips(uuid, text) from public, anon;
grant execute on function public.pos_pay_out_walkin_tips(uuid, text) to authenticated;

create or replace function public.pos_finance_board(p_branch_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_date date;
begin
  perform private.require_branch_access(p_branch_id);
  select business_date into v_date from private.branch_window_at(p_branch_id, now());
  return jsonb_build_object(
    'business_date', v_date,
    'session_id', private.open_session_id(p_branch_id),
    'invoices', coalesce((
      select jsonb_agg(jsonb_build_object(
        'invoice_id', iv.id, 'service_order_id', iv.service_order_id, 'invoice_number', iv.invoice_number,
        'status', iv.status, 'business_date', iv.business_date, 'total', iv.total, 'paid_amount', iv.paid_amount,
        'balance', iv.total - iv.paid_amount,
        'customer_name', case when c.id is null then null else trim(c.first_name || ' ' || c.last_name) end
      ) order by iv.created_at desc)
        from public.invoices iv left join public.customers c on c.id = iv.customer_id
       where iv.branch_id = p_branch_id
         and (iv.business_date = v_date or iv.status in ('ISSUED', 'PARTIALLY_PAID'))), '[]'::jsonb),
    'outstanding', coalesce((
      select sum(total - paid_amount) from public.invoices
       where branch_id = p_branch_id and status in ('ISSUED', 'PARTIALLY_PAID')), 0),
    'today_sales', coalesce((
      select sum(p.amount) from public.payments p join public.invoices iv on iv.id = p.invoice_id
       where p.branch_id = p_branch_id and p.status = 'SUCCESS' and iv.business_date = v_date), 0),
    'unpaid_cash_tips', coalesce((
      select jsonb_agg(jsonb_build_object('employee_id', x.employee_id, 'freelance_name', x.freelance_name,
                                          'nickname', coalesce(e.nickname, x.freelance_name), 'amount', x.amount)
                       order by coalesce(e.nickname, x.freelance_name))
        from (select employee_id, freelance_name, sum(amount) as amount from public.tips
               where branch_id = p_branch_id and status = 'RECORDED' and (method = 'CASH' or employee_id is null)
               group by employee_id, freelance_name) x
        left join public.employees e on e.id = x.employee_id), '[]'::jsonb)
  );
end;
$$;

create or replace function private.create_commission_payout_core(p_company_id uuid, p_period_to date)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id  uuid;
  neg   record;
begin
  if not private.is_company_owner(p_company_id) then
    raise exception 'ไม่มีสิทธิ์' using errcode = 'insufficient_privilege';
  end if;
  if p_period_to is null or p_period_to >= private.company_local_date(p_company_id) then
    raise exception 'สร้างรอบจ่ายได้ถึงเมื่อวานเป็นอย่างมาก' using errcode = 'invalid_parameter_value';
  end if;
  if exists (select 1 from public.commission_payouts where company_id = p_company_id and status = 'DRAFT') then
    raise exception 'มีรอบจ่ายที่ยังเป็นร่างอยู่ กรุณายืนยันหรือยกเลิกก่อน' using errcode = 'check_violation';
  end if;
  perform private.sync_commissions(p_company_id);

  insert into public.commission_payouts (company_id, period_to) values (p_company_id, p_period_to) returning id into v_id;
  update public.commissions set payout_id = v_id
   where company_id = p_company_id and status = 'ACCRUED' and payout_id is null and business_date <= p_period_to;
  update public.commission_adjustments set payout_id = v_id
   where company_id = p_company_id and status = 'OPEN' and payout_id is null and business_date <= p_period_to;
  update public.tips t set commission_payout_id = v_id
    from public.pos_sessions s
   where s.id = t.pos_session_id and t.company_id = p_company_id and t.status = 'RECORDED'
     and t.method <> 'CASH' and t.employee_id is not null and t.commission_payout_id is null and s.business_date <= p_period_to;

  -- ยอดสุทธิติดลบ (หักมากกว่าได้) ยกไปรอบถัดไป
  for neg in
    select x.employee_id from (
      select employee_id, amount from public.commissions where payout_id = v_id
      union all select employee_id, amount from public.commission_adjustments where payout_id = v_id
      union all select employee_id, amount from public.tips where commission_payout_id = v_id
    ) x group by x.employee_id having sum(x.amount) < 0
  loop
    update public.commissions set payout_id = null where payout_id = v_id and employee_id = neg.employee_id;
    update public.commission_adjustments set payout_id = null where payout_id = v_id and employee_id = neg.employee_id;
    update public.tips set commission_payout_id = null where commission_payout_id = v_id and employee_id = neg.employee_id;
  end loop;

  perform private.refresh_payout(v_id);
  return private.payout_view(v_id);
end;
$$;

create or replace function public.therapist_work_summary(p_company_id uuid, p_branch_id uuid, p_from date, p_to date)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
begin
  if not private.is_company_owner(p_company_id) then
    raise exception 'ไม่มีสิทธิ์' using errcode = 'insufficient_privilege';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 366 then
    raise exception 'ช่วงวันที่ต้องไม่เกิน 1 ปี' using errcode = 'invalid_parameter_value';
  end if;
  perform private.sync_commissions(p_company_id);

  return coalesce((
    with work as (
      select a.employee_id,
             count(distinct a.queue_item_id) as services,
             coalesce(round(sum(extract(epoch from (a.completed_at - a.started_at))) / 60), 0)::int as worked_minutes,
             count(*) filter (where a.off_shift_confirmed) as off_shift_count,
             count(*) filter (where a.handover_reason is not null) as handover_count
        from public.service_assignments a
        join public.queue_items q on q.id = a.queue_item_id
       where a.company_id = p_company_id and a.employee_id is not null
         and (p_branch_id is null or a.branch_id = p_branch_id)
         and a.status = 'COMPLETED' and q.status = 'COMPLETED'
         and q.queue_date between p_from and p_to
       group by a.employee_id
    ),
    cm as (
      select c.employee_id,
             sum(c.amount) filter (where c.kind = 'SERVICE') as fee,
             sum(c.amount) filter (where c.kind = 'GUARANTEE') as guarantee
        from public.commissions c
       where c.company_id = p_company_id and c.status <> 'VOID'
         and (p_branch_id is null or c.branch_id = p_branch_id)
         and c.business_date between p_from and p_to
       group by c.employee_id
    ),
    adj as (
      select j.employee_id, sum(j.amount) as amount
        from public.commission_adjustments j
       where j.company_id = p_company_id
         and (p_branch_id is null or j.branch_id = p_branch_id)
         and j.business_date between p_from and p_to
       group by j.employee_id
    ),
    tp as (
      select t.employee_id, t.freelance_name, sum(t.amount) as tips,
             sum(t.amount) filter (where t.method = 'CASH') as tips_cash
        from public.tips t
       where t.company_id = p_company_id
         and (p_branch_id is null or t.branch_id = p_branch_id)
         and t.status <> 'VOID'
         and (t.created_at at time zone 'Asia/Bangkok')::date between p_from and p_to
       group by t.employee_id, t.freelance_name
    ),
    ids as (
      select employee_id from work union select employee_id from cm
      union select employee_id from adj union select employee_id from tp where employee_id is not null
    ),
    regular as (
      select ids.employee_id, e.employee_code, e.nickname, 'REGULAR'::text as kind,
             coalesce(w.services, 0) as services, coalesce(w.worked_minutes, 0) as worked_minutes,
             coalesce(w.off_shift_count, 0) as off_shift_count, coalesce(w.handover_count, 0) as handover_count,
             coalesce(cm.fee, 0) as fee, coalesce(cm.guarantee, 0) as guarantee,
             coalesce(adj.amount, 0) as adjustments, coalesce(tp.tips, 0) as tips,
             coalesce(tp.tips_cash, 0) as tips_cash
        from ids
        join public.employees e on e.id = ids.employee_id
        left join work w on w.employee_id = ids.employee_id
        left join cm on cm.employee_id = ids.employee_id
        left join adj on adj.employee_id = ids.employee_id
        left join tp on tp.employee_id = ids.employee_id
    ),
    -- หมอวิ่ง: คิวที่เสร็จ (ออเดอร์ไม่ถูกยกเลิก) ที่หมอคนสุดท้ายเป็นหมอวิ่ง
    walkin_work as (
      select null::uuid as employee_id, null::text as employee_code, la.freelance_name as nickname, 'WALK_IN'::text as kind,
             count(*) as services,
             coalesce(round(sum(extract(epoch from (la.completed_at - la.started_at))) / 60), 0)::int as worked_minutes,
             0::bigint as off_shift_count, 0::bigint as handover_count,
             coalesce(sum(i.therapist_fee), 0) as fee, 0::numeric as guarantee, 0::numeric as adjustments, 0::numeric as tips, 0::numeric as tips_cash
        from public.queue_items q
        join public.service_order_items i on i.id = q.service_order_item_id
        join public.service_orders so on so.id = i.service_order_id and so.status <> 'CANCELLED'
        join lateral (
          select sa.freelance_name, sa.started_at, sa.completed_at
            from public.service_assignments sa
           where sa.queue_item_id = q.id and sa.status <> 'CANCELLED'
           order by sa.assigned_at desc
           limit 1) la on true
       where q.company_id = p_company_id
         and (p_branch_id is null or q.branch_id = p_branch_id)
         and q.status = 'COMPLETED' and q.queue_date between p_from and p_to
         and la.freelance_name is not null
       group by la.freelance_name
    ),
    -- ทิปของหมอวิ่งในช่วงนี้อาจอยู่คนละวันกับคิว (จ่ายบิลวันหลัง) จึง full join ตามชื่อ
    walkin as (
      select null::uuid as employee_id, null::text as employee_code,
             coalesce(w.nickname, tp.freelance_name) as nickname, 'WALK_IN'::text as kind,
             coalesce(w.services, 0) as services, coalesce(w.worked_minutes, 0) as worked_minutes,
             0::bigint as off_shift_count, 0::bigint as handover_count,
             coalesce(w.fee, 0) as fee, 0::numeric as guarantee, 0::numeric as adjustments,
             coalesce(tp.tips, 0) as tips, coalesce(tp.tips_cash, 0) as tips_cash
        from walkin_work w
        full join (select * from tp where freelance_name is not null) tp on tp.freelance_name = w.nickname
    ),
    x as (select * from regular union all select * from walkin)
    select jsonb_agg(jsonb_build_object(
      'employee_id', x.employee_id,
      'employee_code', x.employee_code,
      'nickname', x.nickname,
      'kind', x.kind,
      'services', x.services,
      'worked_minutes', x.worked_minutes,
      'off_shift_count', x.off_shift_count,
      'handover_count', x.handover_count,
      'fee_estimate', x.fee,
      'guarantee', x.guarantee,
      'adjustments', x.adjustments,
      'tips', x.tips,
      'tips_cash', x.tips_cash,
      'tips_transfer', x.tips - x.tips_cash,
      'pay_total', x.fee + x.guarantee + x.adjustments + x.tips
    ) order by x.fee + x.guarantee + x.adjustments + x.tips desc, x.nickname)
    from x
  ), '[]'::jsonb);
end;
$$;

create or replace function public.shop_statement(p_company_id uuid, p_branch_id uuid, p_from date, p_to date)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tz   text;
  v_rows jsonb;
begin
  if not private.is_company_owner(p_company_id) then
    raise exception 'ไม่มีสิทธิ์' using errcode = 'insufficient_privilege';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 366 then
    raise exception 'ช่วงวันที่ต้องไม่เกิน 1 ปี' using errcode = 'invalid_parameter_value';
  end if;
  if p_branch_id is not null and not exists (
    select 1 from public.branches b where b.id = p_branch_id and b.company_id = p_company_id) then
    raise exception 'ไม่พบสาขา' using errcode = 'invalid_parameter_value';
  end if;
  select coalesce(s.timezone, 'Asia/Bangkok') into v_tz from public.company_settings s where s.company_id = p_company_id;
  v_tz := coalesce(v_tz, 'Asia/Bangkok');
  perform private.sync_commissions(p_company_id);

  with tx as (
    -- บริการที่ชำระแล้ว: รายรับ + ค่ามือของบริการนั้น
    select iv.business_date as d, iv.paid_at as at, ii.branch_id,
           concat_ws(' · ',
             coalesce(si.service_name, ii.description) || ' ' ||
               case when coalesce(si.duration_minutes, ii.duration_minutes) % 30 = 0
                    then trim_scale(coalesce(si.duration_minutes, ii.duration_minutes) / 60.0)::text || ' ชม'
                    else coalesce(si.duration_minutes, ii.duration_minutes)::text || ' นาที' end,
             'หมอ ' || th.names) as title,
           ii.line_total as amount_in,
           coalesce(th.fee, 0) as amount_out,
           (select string_agg(distinct private.payment_method_label(p.method), ' + ' order by private.payment_method_label(p.method))
              from public.payments p where p.invoice_id = iv.id and p.status = 'SUCCESS') as method,
           (select string_agg('หมอ ' || coalesce(e.nickname, t.freelance_name) || ' ฿' || trim_scale(t.amount)::text
                              || ' (' || private.payment_method_label(t.method) || ')', ', ' order by t.created_at, t.id)
              from public.tips t
              left join public.employees e on e.id = t.employee_id
             where t.invoice_id = iv.id and t.status <> 'VOID'
               and ii.id = (
                 select x.id from public.invoice_items x
                  where x.invoice_id = iv.id
                  order by exists (
                    select 1 from public.queue_items q
                      join public.service_assignments sa on sa.queue_item_id = q.id and sa.status <> 'CANCELLED'
                     where q.service_order_item_id = x.service_order_item_id and (sa.employee_id = t.employee_id or sa.freelance_name = t.freelance_name)) desc,
                    x.id
                  limit 1)) as tip
      from public.invoice_items ii
      join public.invoices iv on iv.id = ii.invoice_id
      left join public.service_order_items si on si.id = ii.service_order_item_id
      left join lateral (
        select string_agg(distinct coalesce(e.nickname, sa.freelance_name), ', ') as names,
               sum(coalesce(
                 (select sum(c.amount) from public.commissions c
                   where c.service_assignment_id = sa.id and c.status <> 'VOID'),
                 case when sa.freelance_name is not null then si.therapist_fee end, 0)) as fee
          from public.queue_items q
          join public.service_assignments sa on sa.queue_item_id = q.id and sa.status <> 'CANCELLED'
          left join public.employees e on e.id = sa.employee_id
         where q.service_order_item_id = si.id
      ) th on true
     where iv.company_id = p_company_id and iv.status = 'PAID'
       and (p_branch_id is null or ii.branch_id = p_branch_id)
       and iv.business_date between p_from and p_to
    union all
    -- รายจ่าย (ส่วนกลาง = ไม่มีสาขา แสดงเมื่อดูทุกสาขา)
    select e.occurred_on, e.created_at, e.branch_id,
           e.note || case when e.branch_id is null then ' (ส่วนกลาง)' else '' end,
           0, e.amount,
           case e.payment_source when 'CASH_DRAWER' then 'เงินสด' else 'จ่ายนอกลิ้นชัก' end,
           null::text
      from public.expenses e
     where e.company_id = p_company_id and e.status = 'RECORDED'
       and (case when p_branch_id is null then true else e.branch_id = p_branch_id end)
       and e.occurred_on between p_from and p_to
    union all
    -- การันตีค่ามือ (เติมให้ถึงขั้นต่ำ) รายหมอ รายวัน
    select c.business_date, null, c.branch_id, 'การันตีค่ามือ · หมอ ' || e.nickname, 0, sum(c.amount), null::text, null::text
      from public.commissions c
      join public.employees e on e.id = c.employee_id
     where c.company_id = p_company_id and c.kind = 'GUARANTEE' and c.status <> 'VOID'
       and (p_branch_id is null or c.branch_id = p_branch_id)
       and c.business_date between p_from and p_to
     group by c.business_date, c.branch_id, e.nickname
    having sum(c.amount) <> 0
    union all
    -- ปรับค่าแรง (บวก = จ่ายเพิ่ม · ลบ = หักคืน)
    select a.business_date, a.created_at, a.branch_id,
           concat_ws(' · ', 'ปรับค่าแรง', 'หมอ ' || e.nickname, a.reason),
           case when a.amount < 0 then -a.amount else 0 end,
           case when a.amount > 0 then a.amount else 0 end,
           null::text, null::text
      from public.commission_adjustments a
      join public.employees e on e.id = a.employee_id
     where a.company_id = p_company_id and a.amount <> 0
       and (case when p_branch_id is null then true else a.branch_id = p_branch_id end)
       and a.business_date between p_from and p_to
    union all
    -- คืนเงินลูกค้า
    select coalesce(s.business_date, (r.refunded_at at time zone v_tz)::date), r.refunded_at, r.branch_id,
           concat_ws(' · ', 'คืนเงิน', coalesce(iv.receipt_number, iv.invoice_number), r.reason),
           0, r.amount,
           case r.method when 'CASH' then 'เงินสด' else 'โอน' end,
           null::text
      from public.payment_refunds r
      join public.invoices iv on iv.id = r.invoice_id
      left join public.pos_sessions s on s.id = r.pos_session_id
     where r.company_id = p_company_id
       and (p_branch_id is null or r.branch_id = p_branch_id)
       and coalesce(s.business_date, (r.refunded_at at time zone v_tz)::date) between p_from and p_to
    union all
    -- มัดจำที่ริบ (ลูกค้าไม่มา/ยกเลิกเกินกำหนด)
    select (b.starts_at at time zone v_tz)::date, b.starts_at, dep.branch_id,
           'ริบมัดจำ · ' || b.booking_code, dep.amount, 0, null::text, null::text
      from public.booking_deposits dep
      join public.bookings b on b.id = dep.booking_id
     where dep.company_id = p_company_id and dep.status = 'VERIFIED' and dep.refund_status = 'FORFEITED'
       and (p_branch_id is null or dep.branch_id = p_branch_id)
       and (b.starts_at at time zone v_tz)::date between p_from and p_to
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'date', tx.d,
           -- ไม่มีเวลา (รายการรายวัน) = สิ้นวัน
           'time', coalesce(to_char(tx.at at time zone v_tz, 'HH24:MI'), '23:59'),
           'branch', b.name, 'branch_code', b.code,
           'title', tx.title, 'method', tx.method, 'tip', tx.tip,
           'in', round(tx.amount_in, 2), 'out', round(tx.amount_out, 2))
           order by tx.d, coalesce(to_char(tx.at at time zone v_tz, 'HH24:MI'), '23:59'), tx.at, tx.title), '[]'::jsonb)
    into v_rows
    from tx
    left join public.branches b on b.id = tx.branch_id
   where tx.amount_in <> 0 or tx.amount_out <> 0;

  return jsonb_build_object(
    'company', (select jsonb_build_object('name', c.name, 'legal_name', c.legal_name, 'tax_id', c.tax_id)
                  from public.companies c where c.id = p_company_id),
    'branch', (select jsonb_build_object('name', b.name, 'code', b.code, 'address', b.address, 'phone', b.phone)
                 from public.branches b where b.id = p_branch_id),
    'from', p_from, 'to', p_to,
    'generated_at', now(),
    'rows', v_rows
  );
end;
$$;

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
                             where t.invoice_id = iv.id and t.employee_id is not distinct from a.employee_id
                               and t.freelance_name is not distinct from a.freelance_name and t.status = 'RECORDED'), 0),
    'tip_paid', coalesce((select sum(t.amount) from public.tips t
                           where t.invoice_id = iv.id and t.employee_id is not distinct from a.employee_id
                             and t.freelance_name is not distinct from a.freelance_name and t.status = 'PAID_OUT'), 0),
    'has_other_queues', exists (
      select 1 from public.invoice_items ii
        join public.queue_items q2 on q2.service_order_item_id = ii.service_order_item_id and q2.id <> q.id
        join public.service_assignments a2 on a2.queue_item_id = q2.id and a2.status <> 'CANCELLED'
       where ii.invoice_id = iv.id and a2.employee_id is not distinct from a.employee_id
         and a2.freelance_name is not distinct from a.freelance_name),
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

  -- ทิปที่ยังไม่จ่ายออกย้ายตามหมอ (หมอประจำและหมอวิ่ง)
  if not v_same then
    select i.id into v_invoice from public.invoice_items ii join public.invoices i on i.id = ii.invoice_id
     where ii.service_order_item_id = q.service_order_item_id and i.status not in ('DRAFT', 'VOID')
     limit 1;
    v_move := not exists (
        select 1 from public.invoice_items ii
          join public.queue_items q2 on q2.service_order_item_id = ii.service_order_item_id and q2.id <> q.id
          join public.service_assignments a2 on a2.queue_item_id = q2.id and a2.status <> 'CANCELLED'
         where ii.invoice_id = v_invoice and a2.employee_id is not distinct from a.employee_id
           and a2.freelance_name is not distinct from a.freelance_name)
      or coalesce(p_move_tip, false);
    if v_move then
      for t in select * from public.tips
                where invoice_id = v_invoice and employee_id is not distinct from a.employee_id
                  and freelance_name is not distinct from a.freelance_name and status = 'RECORDED' for update loop
        update public.tips set status = 'VOID', voided_at = now(), void_reason = left('ย้ายทิป: ' || v_reason, 500)
         where id = t.id;
        insert into public.tips (company_id, branch_id, invoice_id, payment_id, employee_id, freelance_name, pos_session_id, method, amount)
        values (t.company_id, t.branch_id, t.invoice_id, t.payment_id, p_employee_id, v_name, t.pos_session_id, t.method, t.amount);
      end loop;
    end if;
  end if;

  insert into public.service_edit_logs (company_id, branch_id, queue_item_id, kind, from_label, to_label, reason, edited_by)
  values (q.company_id, q.branch_id, q.id, 'THERAPIST', v_from, v_to, v_reason, auth.uid());

  perform private.sync_commissions(q.company_id);
  return public.owner_queue_edit_context(q.id);
end;
$$;

-- -----------------------------------------------------------------------------
-- 2) รายจ่าย
-- -----------------------------------------------------------------------------
create or replace function private.tg_expenses_guard()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if (new.company_id, new.branch_id, new.expense_scope, new.payment_source, new.pos_session_id, new.recorded_by)
     is distinct from
     (old.company_id, old.branch_id, old.expense_scope, old.payment_source, old.pos_session_id, old.recorded_by)
     or (coalesce(current_setting('app.owner_edit', true), '') <> 'on'
         and (new.amount, new.note, new.photo_path, new.occurred_on, new.is_large)
             is distinct from (old.amount, old.note, old.photo_path, old.occurred_on, old.is_large)) then
    raise exception 'รายจ่ายที่บันทึกแล้วแก้ไขไม่ได้ (เจ้าของร้านแก้ได้จากหน้ารายจ่าย)' using errcode = 'check_violation';
  end if;
  if old.status = 'VOID' and new.status <> 'VOID' then
    raise exception 'รายจ่ายที่ยกเลิกแล้วกลับมาใช้ไม่ได้' using errcode = 'check_violation';
  end if;
  return new;
end;
$$;

-- OWNER แก้รายจ่าย: จำนวนเงิน / หมายเหตุ / วันที่จ่าย / รูป (p_photo_path = NULL คือใช้รูปเดิม)
--   จ่ายจากลิ้นชักและกะยังเปิด: ส่วนต่างของยอดลงเป็นเงินเข้า/ออกของกะ
create or replace function public.owner_update_expense(
  p_expense_id   uuid,
  p_amount       numeric,
  p_note         text,
  p_occurred_on  date,
  p_photo_path   text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  e            public.expenses;
  v_amount     numeric(12,2) := round(p_amount, 2);
  v_diff       numeric(12,2);
  v_threshold  numeric;
  v_tz         text;
begin
  select * into e from public.expenses where id = p_expense_id for update;
  if e.id is null then
    raise exception 'ไม่พบรายจ่าย' using errcode = 'no_data_found';
  end if;
  if not private.is_company_owner(e.company_id) then
    raise exception 'เฉพาะเจ้าของร้านเท่านั้น' using errcode = 'insufficient_privilege';
  end if;
  if e.status <> 'RECORDED' then
    raise exception 'รายจ่ายที่ยกเลิกแล้วแก้ไม่ได้' using errcode = 'check_violation';
  end if;
  if v_amount is null or v_amount <= 0 then
    raise exception 'จำนวนเงินต้องมากกว่า 0' using errcode = 'invalid_parameter_value';
  end if;
  if p_note is null or char_length(trim(p_note)) = 0 then
    raise exception 'กรุณาระบุหมายเหตุ' using errcode = 'invalid_parameter_value';
  end if;
  select large_expense_threshold, timezone into v_threshold, v_tz from public.company_settings where company_id = e.company_id;
  if p_occurred_on is null or p_occurred_on > (now() at time zone v_tz)::date then
    raise exception 'วันที่จ่ายต้องไม่เป็นวันในอนาคต' using errcode = 'invalid_parameter_value';
  end if;
  if p_photo_path is not null and (
       split_part(p_photo_path, '/', 1) <> e.company_id::text
       or split_part(p_photo_path, '/', 2) <> coalesce(e.branch_id::text, 'hq')
       or not exists (select 1 from storage.objects where bucket_id = 'expense-photos' and name = p_photo_path)) then
    raise exception 'กรุณาแนบรูปหลักฐาน' using errcode = 'invalid_parameter_value';
  end if;
  -- ย้ายออกจากงวดที่ล็อกแล้วก็ไม่ได้ (ฝั่งวันใหม่ trigger ตรวจให้)
  perform private.assert_period_open(e.company_id, e.occurred_on);

  perform set_config('app.audit_reason', 'เจ้าของร้านแก้รายจ่าย', true);
  perform set_config('app.owner_edit', 'on', true);
  update public.expenses
     set amount = v_amount,
         note = left(trim(p_note), 500),
         occurred_on = p_occurred_on,
         photo_path = coalesce(p_photo_path, photo_path),
         is_large = v_amount > v_threshold
   where id = e.id;
  perform set_config('app.owner_edit', '', true);

  v_diff := v_amount - e.amount;
  if v_diff <> 0 and exists (select 1 from public.pos_sessions where id = e.pos_session_id and status = 'OPEN') then
    insert into public.pos_cash_movements (company_id, branch_id, pos_session_id, movement_type, category, amount, reason, expense_id)
    values (e.company_id, e.branch_id, e.pos_session_id,
            case when v_diff > 0 then 'CASH_OUT' else 'CASH_IN' end,
            case when v_diff > 0 then 'EXPENSE' else 'EXPENSE_REVERSAL' end,
            abs(v_diff), left('แก้รายจ่าย: ' || trim(p_note), 500), e.id);
  end if;
end;
$$;
revoke all on function public.owner_update_expense(uuid, numeric, text, date, text) from public, anon;
grant execute on function public.owner_update_expense(uuid, numeric, text, date, text) to authenticated;

-- ยกเลิกรายจ่าย: เจ้าของร้านยกเลิกได้เลย · พนักงานได้แค่ส่งคำขอ
create or replace function public.pos_void_expense(p_expense_id uuid, p_reason text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  e        public.expenses;
  v_owner  boolean;
  v_open   boolean;
begin
  select * into e from public.expenses where id = p_expense_id for update;
  if e.id is null then
    raise exception 'ไม่พบรายจ่าย' using errcode = 'no_data_found';
  end if;
  v_owner := private.is_company_owner(e.company_id);
  if not v_owner and (e.branch_id is null or not private.has_branch_access(e.branch_id)) then
    raise exception 'ไม่มีสิทธิ์' using errcode = 'insufficient_privilege';
  end if;
  if e.status = 'VOID' then
    raise exception 'รายจ่ายนี้ยกเลิกแล้ว' using errcode = 'check_violation';
  end if;
  if p_reason is null or char_length(trim(p_reason)) < 3 then
    raise exception 'กรุณาระบุเหตุผล' using errcode = 'invalid_parameter_value';
  end if;
  v_open := e.pos_session_id is not null
            and (select status from public.pos_sessions where id = e.pos_session_id) = 'OPEN';

  if not v_owner then
    update public.expenses
       set void_requested_at = now(), void_requested_by = auth.uid(), void_request_reason = left(trim(p_reason), 500)
     where id = e.id;
    return 'REQUESTED';
  end if;

  perform set_config('app.audit_reason', trim(p_reason), true);
  if v_open then
    insert into public.pos_cash_movements (company_id, branch_id, pos_session_id, movement_type, category, amount, reason, expense_id)
    values (e.company_id, e.branch_id, e.pos_session_id, 'CASH_IN', 'EXPENSE_REVERSAL', e.amount,
            'ยกเลิกรายจ่าย: ' || left(trim(p_reason), 400), e.id);
  end if;
  update public.expenses
     set status = 'VOID', voided_at = now(), voided_by = auth.uid(), void_reason = left(trim(p_reason), 500)
   where id = e.id;
  return 'VOIDED';
end;
$$;
