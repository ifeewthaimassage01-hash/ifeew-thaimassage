-- =============================================================================
-- สรุปประจำวันทาง LINE: แยกค่าแรงหมอวิ่งออกจากค่าแรงหมอ (total/branches.walkin_pay)
--   · ข้อความสำรองเลิกแสดง “นัดพรุ่งนี้”
--   therapist_pay ยังเป็นยอดรวมเหมือนเดิม — Edge Function รุ่นเก่าจึงแสดงยอดถูกต้องระหว่างรอ deploy
-- =============================================================================
create or replace function private.line_daily_summary_data(p_company_id uuid, p_date date)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tz       text;
  v_branches jsonb;
  v_total    jsonb;
begin
  select coalesce(s.timezone, 'Asia/Bangkok') into v_tz from public.company_settings s where s.company_id = p_company_id;
  v_tz := coalesce(v_tz, 'Asia/Bangkok');
  perform private.sync_commissions(p_company_id);

  with br as (
    select b.id, b.name, b.sort_order from public.branches b where b.company_id = p_company_id and b.is_active
  ),
  fin as (
    select f.branch_id, sum(f.net_revenue) as revenue, sum(f.expenses) as expenses, sum(f.commission_cost) as commission
      from private.daily_finance(p_company_id, p_date, p_date) f group by f.branch_id
  ),
  done as (
    -- คิวที่เสร็จวันนี้ + หมอคนสุดท้าย (หมอวิ่ง = freelance_name)
    select q.branch_id, i.therapist_fee, so.channel, la.freelance_name
      from public.queue_items q
      join public.service_order_items i on i.id = q.service_order_item_id
      join public.service_orders so on so.id = i.service_order_id and so.status <> 'CANCELLED'
      left join lateral (
        select sa.freelance_name from public.service_assignments sa
         where sa.queue_item_id = q.id and sa.status <> 'CANCELLED' order by sa.assigned_at desc limit 1) la on true
     where q.company_id = p_company_id and q.status = 'COMPLETED' and q.queue_date = p_date
  ),
  svc as (
    select d.branch_id, count(*) as customers,
           count(*) filter (where d.channel <> 'WALK_IN') as from_booking,
           coalesce(sum(d.therapist_fee) filter (where d.freelance_name is not null), 0) as walkin_fee
      from done d group by d.branch_id
  ),
  bk as (
    select b.branch_id,
           count(*) filter (where b.status = 'CANCELLED') as cancelled,
           count(*) filter (where b.status = 'NO_SHOW') as no_show
      from public.bookings b
     where b.company_id = p_company_id and (b.starts_at at time zone v_tz)::date = p_date
     group by b.branch_id
  ),
  rows as (
    select br.id, br.name, br.sort_order,
           coalesce(fin.revenue, 0) as revenue,
           coalesce(fin.expenses, 0) as expenses,
           coalesce(fin.commission, 0) + coalesce(svc.walkin_fee, 0) as therapist_pay,
           coalesce(svc.walkin_fee, 0) as walkin_pay,
           coalesce(fin.revenue, 0) - coalesce(fin.expenses, 0) - coalesce(fin.commission, 0) - coalesce(svc.walkin_fee, 0) as net,
           coalesce(svc.customers, 0) as customers,
           coalesce(svc.from_booking, 0) as from_booking,
           coalesce(bk.cancelled, 0) as cancelled,
           coalesce(bk.no_show, 0) as no_show
      from br
      left join fin on fin.branch_id = br.id
      left join svc on svc.branch_id = br.id
      left join bk on bk.branch_id = br.id
  )
  select jsonb_agg(jsonb_build_object(
           'name', r.name, 'revenue', r.revenue, 'expenses', r.expenses, 'therapist_pay', r.therapist_pay, 'walkin_pay', r.walkin_pay,
           'net', r.net, 'customers', r.customers, 'from_booking', r.from_booking,
           'cancelled', r.cancelled, 'no_show', r.no_show) order by r.sort_order, r.name),
         jsonb_build_object(
           'revenue', coalesce(sum(r.revenue), 0), 'expenses', coalesce(sum(r.expenses), 0),
           'therapist_pay', coalesce(sum(r.therapist_pay), 0), 'walkin_pay', coalesce(sum(r.walkin_pay), 0), 'net', coalesce(sum(r.net), 0),
           'customers', coalesce(sum(r.customers), 0), 'from_booking', coalesce(sum(r.from_booking), 0),
           'cancelled', coalesce(sum(r.cancelled), 0), 'no_show', coalesce(sum(r.no_show), 0))
    into v_branches, v_total
    from rows r;

  return jsonb_build_object(
    'date', p_date,
    'date_label', to_char(p_date, 'DD/MM/YYYY'),
    'total', v_total,
    'branches', case when jsonb_array_length(coalesce(v_branches, '[]'::jsonb)) > 1 then v_branches else '[]'::jsonb end,
    -- เรื่องที่ต้องดู (ณ ตอนส่ง)
    'pending_slips', (select count(*) from public.booking_deposits d
                       where d.company_id = p_company_id and d.status = 'PENDING_REVIEW'),
    'unpaid_bills', (select count(*) from public.invoices iv
                      where iv.company_id = p_company_id and iv.status in ('ISSUED', 'PARTIALLY_PAID')),
    'unpaid_amount', (select coalesce(sum(iv.total - iv.paid_amount), 0) from public.invoices iv
                       where iv.company_id = p_company_id and iv.status in ('ISSUED', 'PARTIALLY_PAID')),
    'tomorrow_bookings', (select count(*) from public.bookings b
                           where b.company_id = p_company_id and b.status in ('PENDING', 'CONFIRMED')
                             and (b.starts_at at time zone v_tz)::date = p_date + 1)
  );
end;
$$;

create or replace function private.line_daily_summary_text(p jsonb, p_title text)
returns text
language sql
immutable
set search_path = ''
as $$
  select concat_ws(E'\n',
    '📊 ' || p_title,
    'ยอดสุทธิ ' || private.line_baht((p->'total'->>'net')::numeric),
    'รายได้ ' || private.line_baht((p->'total'->>'revenue')::numeric),
    'รายจ่าย ' || private.line_baht((p->'total'->>'expenses')::numeric),
    -- therapist_pay = หมอประจำ + หมอวิ่ง · แสดงแยกกัน
    'ค่าแรงหมอ ' || private.line_baht((p->'total'->>'therapist_pay')::numeric - coalesce((p->'total'->>'walkin_pay')::numeric, 0)),
    'ค่าแรงหมอวิ่ง ' || private.line_baht(coalesce((p->'total'->>'walkin_pay')::numeric, 0)),
    'ลูกค้า ' || (p->'total'->>'customers') || ' คน',
    case when (p->>'pending_slips')::int > 0 then 'สลิปรอตรวจ ' || (p->>'pending_slips') || ' รายการ' end,
    case when (p->>'unpaid_bills')::int > 0 then 'บิลค้างชำระ ' || (p->>'unpaid_bills') || ' บิล' end);
$$;
