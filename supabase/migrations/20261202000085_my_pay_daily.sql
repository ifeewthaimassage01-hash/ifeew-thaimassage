-- =============================================================================
-- 085 — รายได้ของฉัน: พนักงานดูค่าแรงรายวันของ "บัญชีที่ล็อกอินอยู่" เท่านั้น
--   public.my_pay_daily(from, to) — หาพนักงานจาก auth.uid() (ไม่รับรหัสพนักงานจากหน้าเว็บ ดูของคนอื่นไม่ได้)
--   รูปแบบผลลัพธ์เหมือน therapist_pay_daily (วันละ 1 แถว + รายการงาน)
--   รวมทุกสาขาของบริษัท · ต้องมีแถว employees ที่ ACTIVE ผูกกับบัญชีนี้
-- =============================================================================

create or replace function public.my_pay_daily(p_from date, p_to date)
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_company  uuid;
  v_employee uuid;
begin
  if auth.uid() is null then
    raise exception 'ไม่มีสิทธิ์' using errcode = 'insufficient_privilege';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 366 then
    raise exception 'ช่วงวันที่ต้องไม่เกิน 1 ปี' using errcode = 'invalid_parameter_value';
  end if;

  select e.id, e.company_id into v_employee, v_company
    from public.employees e
   where e.user_id = auth.uid() and e.status = 'ACTIVE'
   order by e.created_at
   limit 1;
  if v_employee is null then
    return '[]'::jsonb; -- เจ้าของร้านหรือบัญชีที่ไม่ใช่พนักงานนวด: ไม่มีรายได้ให้แสดง
  end if;

  perform private.sync_commissions(v_company);

  return coalesce((
    with jobs as (
      select c.business_date as d,
             a.started_at,
             i.service_name,
             i.duration_minutes,
             c.amount as fee,
             a.handover_reason is not null as handover
        from public.commissions c
        join public.service_assignments a on a.id = c.service_assignment_id
        join public.queue_items q on q.id = a.queue_item_id
        join public.service_order_items i on i.id = q.service_order_item_id
       where c.company_id = v_company and c.employee_id = v_employee
         and c.kind = 'SERVICE' and c.status <> 'VOID'
         and c.business_date between p_from and p_to
    ),
    gu as (
      select c.business_date as d, sum(c.amount) as amount, max(c.base_amount) as base
        from public.commissions c
       where c.company_id = v_company and c.employee_id = v_employee
         and c.kind = 'GUARANTEE' and c.status <> 'VOID'
         and c.business_date between p_from and p_to
       group by 1
    ),
    adj as (
      select j.business_date as d, sum(j.amount) as amount
        from public.commission_adjustments j
       where j.company_id = v_company and j.employee_id = v_employee
         and j.business_date between p_from and p_to
       group by 1
    ),
    tp as (
      select (t.created_at at time zone 'Asia/Bangkok')::date as d, sum(t.amount) as amount
        from public.tips t
       where t.company_id = v_company and t.employee_id = v_employee
         and t.status <> 'VOID'
         and (t.created_at at time zone 'Asia/Bangkok')::date between p_from and p_to
       group by 1
    ),
    days as (select d from jobs union select d from gu union select d from adj union select d from tp),
    s as (
      select days.d,
             (select count(*) from jobs where jobs.d = days.d) as services,
             coalesce((select sum(fee) from jobs where jobs.d = days.d), 0) as fee,
             coalesce((select amount from gu where gu.d = days.d), 0) as guarantee,
             (select base from gu where gu.d = days.d) as guarantee_base,
             coalesce((select amount from adj where adj.d = days.d), 0) as adjustments,
             coalesce((select amount from tp where tp.d = days.d), 0) as tips
        from days
    )
    select jsonb_agg(jsonb_build_object(
      'date', s.d,
      'services', s.services,
      'fee', s.fee,
      'guarantee', s.guarantee,
      'guarantee_base', s.guarantee_base,
      'adjustments', s.adjustments,
      'tips', s.tips,
      'total', s.fee + s.guarantee + s.adjustments + s.tips,
      'jobs', coalesce((
        select jsonb_agg(jsonb_build_object(
                 'time', to_char(jobs.started_at at time zone 'Asia/Bangkok', 'HH24:MI'),
                 'service_name', jobs.service_name,
                 'minutes', jobs.duration_minutes,
                 'fee', jobs.fee,
                 'handover', jobs.handover) order by jobs.started_at)
          from jobs where jobs.d = s.d), '[]'::jsonb)
    ) order by s.d desc)
    from s
  ), '[]'::jsonb);
end;
$$;

revoke all on function public.my_pay_daily(date, date) from public, anon;
grant execute on function public.my_pay_daily(date, date) to authenticated;
