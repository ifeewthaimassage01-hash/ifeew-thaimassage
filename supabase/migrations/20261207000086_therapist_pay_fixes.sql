-- =============================================================================
-- 086 — แก้ค่าแรงหมอ 2 จุด
--   1) เงินเติมประกันมือ: หักเฉพาะงานที่ "ได้ค่ามือจริง" (บิลจ่ายครบ ไม่ถูกคืนเงินเต็มจำนวน)
--      เดิมหักทุกงานที่นวดจบ → บิลไม่จ่าย/ถูก Void หมอได้ต่ำกว่ายอดประกัน
--   2) บิลถูก Void แล้วออกใหม่และจ่าย: กู้รายการค่ามือ VOID กลับมา (เดิมค้าง VOID ตลอด)
--   หมายเหตุ: sync จะคำนวณย้อนหลังตามกติกาใหม่เอง (ประกันมือ 62 วัน, ค่ามือเฉพาะงวดที่ยังไม่ล็อก)
-- =============================================================================

-- แทนที่ 046 (เปลี่ยนเฉพาะเงื่อนไขของ earned)
create or replace function private.compute_guarantee(p_employee_id uuid, p_branch_id uuid, p_date date)
returns table (rate numeric, earned numeric, has_shift boolean, attended boolean, override_grant boolean,
               qualified boolean, topup numeric)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  e public.employees;
begin
  select * into e from public.employees where id = p_employee_id;

  select r.daily_amount into rate from public.employee_guarantee_rates r
   where r.employee_id = e.id and r.status = 'ACTIVE'
     and r.effective_from <= p_date and (r.effective_to is null or r.effective_to > p_date);
  rate := case when e.employment_type = 'REGULAR' then coalesce(rate, 0) else 0 end;

  select coalesce(sum(private.assignment_fee(a.id)), 0) into earned
    from public.service_assignments a
    join public.queue_items q on q.id = a.queue_item_id
   where a.employee_id = e.id and a.branch_id = p_branch_id and q.queue_date = p_date
     and a.status = 'COMPLETED' and q.status = 'COMPLETED'
     and exists (select 1 from public.invoice_items ii join public.invoices iv on iv.id = ii.invoice_id
                  where ii.service_order_item_id = q.service_order_item_id
                    and iv.status = 'PAID' and iv.refunded_amount < iv.total)
     -- จ่ายไปแล้วถูกหักคืน: ไม่นับเป็นเงินที่ทำได้
     and not exists (select 1 from public.commissions c
                       join public.commission_adjustments x on x.commission_id = c.id and x.source = 'VOID_REVERSAL'
                      where c.service_assignment_id = a.id);

  attended := exists (select 1 from public.staff_attendances
                       where employee_id = e.id and business_date = p_date and branch_id = p_branch_id);
  has_shift := attended;

  select o.grant_guarantee into override_grant from public.guarantee_overrides o
   where o.employee_id = e.id and o.business_date = p_date and o.branch_id = p_branch_id;

  qualified := rate > 0 and coalesce(override_grant, attended);
  topup := case when qualified then greatest(rate - earned, 0) else 0 end;
  return next;
end;
$$;

revoke all on function private.compute_guarantee(uuid, uuid, date) from public;

-- แทนที่ 046 (เพิ่มข้อ 3: กู้ค่ามือที่กลับมาถึงเกณฑ์)
create or replace function private.sync_commissions_core(p_company_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today  date := private.company_local_date(p_company_id);
  r        record;
  g        record;
begin
  -- 1) ค่ามือบริการที่ถึงเกณฑ์ (จบ + Invoice จ่ายครบ ไม่ถูกคืนเงินเต็มจำนวน) และยังไม่มีแถว
  insert into public.commissions (company_id, branch_id, employee_id, business_date, kind, service_assignment_id,
                                  base_amount, share_ratio, amount)
  select a.company_id, a.branch_id, a.employee_id, q.queue_date, 'SERVICE', a.id, i.therapist_fee,
         case when i.therapist_fee > 0 then round(private.assignment_fee(a.id) / i.therapist_fee, 6) end,
         private.assignment_fee(a.id)
    from public.service_assignments a
    join public.queue_items q on q.id = a.queue_item_id
    join public.service_order_items i on i.id = q.service_order_item_id
   where a.company_id = p_company_id and a.status = 'COMPLETED' and q.status = 'COMPLETED'
     and a.employee_id is not null   -- (033) หมอวิ่งแบบกรอกชื่อไม่มีค่ามือในระบบ
     and not private.period_locked(p_company_id, q.queue_date)
     and not exists (select 1 from public.commissions x where x.service_assignment_id = a.id)
     and exists (select 1 from public.invoice_items ii join public.invoices iv on iv.id = ii.invoice_id
                  where ii.service_order_item_id = i.id and iv.status = 'PAID' and iv.refunded_amount < iv.total);

  -- 2) ค่ามือบริการที่ไม่ถึงเกณฑ์แล้ว (Void / คืนเงินเต็มจำนวน)
  for r in
    select c2.* from public.commissions c2
      join public.service_assignments a on a.id = c2.service_assignment_id
      join public.queue_items q on q.id = a.queue_item_id
     where c2.company_id = p_company_id and c2.kind = 'SERVICE' and c2.status <> 'VOID'
       and not exists (select 1 from public.invoice_items ii join public.invoices iv on iv.id = ii.invoice_id
                        where ii.service_order_item_id = q.service_order_item_id
                          and iv.status = 'PAID' and iv.refunded_amount < iv.total)
       and not exists (select 1 from public.commission_adjustments x
                        where x.commission_id = c2.id and x.source = 'VOID_REVERSAL')
     for update of c2
  loop
    if r.status = 'ACCRUED' then
      update public.commissions set status = 'VOID', payout_id = null, void_reason = 'Invoice ถูก Void/คืนเงินเต็มจำนวน'
       where id = r.id;
    else
      insert into public.commission_adjustments (company_id, branch_id, employee_id, business_date, amount, source,
                                                 commission_id, reason)
      values (r.company_id, r.branch_id, r.employee_id, v_today, -r.amount, 'VOID_REVERSAL', r.id,
              'กลับรายการค่ามือ (Invoice ถูก Void/คืนเงินเต็มจำนวนหลังจ่ายแล้ว)');
    end if;
  end loop;

  -- 3) ค่ามือที่เคยกลับรายการ แต่ออกบิลใหม่และจ่ายครบแล้ว
  update public.commissions c
     set status = 'ACCRUED', void_reason = null, amount = private.assignment_fee(a.id), base_amount = i.therapist_fee,
         share_ratio = case when i.therapist_fee > 0 then round(private.assignment_fee(a.id) / i.therapist_fee, 6) end
    from public.service_assignments a
    join public.queue_items q on q.id = a.queue_item_id
    join public.service_order_items i on i.id = q.service_order_item_id
   where c.service_assignment_id = a.id
     and c.company_id = p_company_id and c.kind = 'SERVICE' and c.status = 'VOID'
     and a.status = 'COMPLETED' and q.status = 'COMPLETED'
     and not private.period_locked(p_company_id, c.business_date)
     and exists (select 1 from public.invoice_items ii join public.invoices iv on iv.id = ii.invoice_id
                  where ii.service_order_item_id = i.id and iv.status = 'PAID' and iv.refunded_amount < iv.total);

  -- 4) ประกันมือ: วันที่หมอประจำเช็คชื่อเข้างาน (รวมวันนี้) + แถวประกันมือเดิม ย้อนหลังไม่เกิน 62 วัน
  for g in
    select a.employee_id, a.branch_id, a.business_date as d
      from public.staff_attendances a
      join public.employees e on e.id = a.employee_id and e.employment_type = 'REGULAR'
     where a.company_id = p_company_id and a.business_date >= v_today - 62
       and exists (select 1 from public.employee_guarantee_rates gr where gr.employee_id = a.employee_id and gr.status = 'ACTIVE')
    union
    select o.employee_id, o.branch_id, o.business_date
      from public.guarantee_overrides o
     where o.company_id = p_company_id and o.business_date >= v_today - 62
    union
    select c3.employee_id, c3.branch_id, c3.business_date
      from public.commissions c3
     where c3.company_id = p_company_id and c3.kind = 'GUARANTEE' and c3.status <> 'VOID'
       and c3.business_date >= v_today - 62
  loop
    perform private.sync_guarantee_day(p_company_id, g.employee_id, g.branch_id, g.d);
  end loop;
end;
$$;

revoke all on function private.sync_commissions_core(uuid) from public;
