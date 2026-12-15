-- 093 — แดชบอร์ดเจ้าของร้านหักค่าแรงหมอวิ่งด้วย ให้ตัวเลขตรงกับรายงานการเงิน (092)
--   daily_finance_all = daily_finance + ค่าแรงหมอวิ่งใน expenses / หักออกจาก gross_profit
--   owner_dashboard (023) เปลี่ยนไปใช้ตัวนี้ · daily_finance เดิมไม่แตะ (สรุปเงินสาขา/LINE บวกค่าแรงหมอวิ่งแยกเองอยู่แล้ว)

create or replace function private.daily_finance_all(p_company_id uuid, p_from date, p_to date)
returns table (
  business_date date, branch_id uuid,
  cash_sales numeric, transfer_sales numeric, qr_sales numeric, deposit_applied numeric,
  refunds numeric, forfeited_deposits numeric, expenses numeric, commission_cost numeric,
  net_revenue numeric, gross_profit numeric
)
language sql
stable
security definer
set search_path = ''
as $$
  select d.business_date, d.branch_id, d.cash_sales, d.transfer_sales, d.qr_sales, d.deposit_applied,
         d.refunds, d.forfeited_deposits, d.expenses + coalesce(w.fee, 0), d.commission_cost,
         d.net_revenue, d.gross_profit - coalesce(w.fee, 0)
    from private.daily_finance(p_company_id, p_from, p_to) d
    left join (
      -- ค่าแรงหมอวิ่ง (กรอกชื่อ ไม่มีบัญชี): นับเมื่อให้บริการเสร็จ ตามหมอคนสุดท้ายของคิว
      select q.queue_date as d, q.branch_id, sum(i.therapist_fee) as fee
        from public.queue_items q
        join public.service_order_items i on i.id = q.service_order_item_id
        join public.service_orders so on so.id = i.service_order_id and so.status <> 'CANCELLED'
        join lateral (
          select sa.freelance_name from public.service_assignments sa
           where sa.queue_item_id = q.id and sa.status <> 'CANCELLED'
           order by sa.assigned_at desc limit 1) a on a.freelance_name is not null
       where q.company_id = p_company_id and q.status = 'COMPLETED' and q.queue_date between p_from and p_to
       group by q.queue_date, q.branch_id
    ) w on w.d = d.business_date and w.branch_id = d.branch_id;
$$;

revoke all on function private.daily_finance_all(uuid, date, date) from public;

create or replace function public.owner_dashboard(p_company_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_today date;
  v_m0    date;
  v_y0    date;
begin
  if not private.is_company_owner(p_company_id) then
    raise exception 'ไม่มีสิทธิ์' using errcode = 'insufficient_privilege';
  end if;
  perform private.sync_commissions(p_company_id);
  v_today := private.company_local_date(p_company_id);
  v_m0 := date_trunc('month', v_today)::date;
  v_y0 := date_trunc('year', v_today)::date;

  return jsonb_build_object(
    'today', v_today,
    'kpis', (
      with f as (select * from private.daily_finance_all(p_company_id, (v_y0 - interval '1 year')::date, v_today))
      select jsonb_build_object(
        'today', (select jsonb_build_object('revenue', coalesce(sum(net_revenue), 0), 'expenses', coalesce(sum(expenses), 0),
                                            'profit', coalesce(sum(gross_profit), 0)) from f where business_date = v_today),
        'yesterday', (select jsonb_build_object('revenue', coalesce(sum(net_revenue), 0)) from f where business_date = v_today - 1),
        'month', (select jsonb_build_object('revenue', coalesce(sum(net_revenue), 0), 'expenses', coalesce(sum(expenses), 0),
                                            'commission', coalesce(sum(commission_cost), 0), 'profit', coalesce(sum(gross_profit), 0))
                    from f where business_date >= v_m0),
        'prev_month_same_period', (select jsonb_build_object('revenue', coalesce(sum(net_revenue), 0))
                    from f where business_date between (v_m0 - interval '1 month')::date
                                                   and (v_today - interval '1 month')::date),
        'year', (select jsonb_build_object('revenue', coalesce(sum(net_revenue), 0), 'profit', coalesce(sum(gross_profit), 0))
                   from f where business_date >= v_y0),
        'prev_year_same_period', (select jsonb_build_object('revenue', coalesce(sum(net_revenue), 0))
                   from f where business_date between (v_y0 - interval '1 year')::date and (v_today - interval '1 year')::date))),
    'hq_expenses_month', (select coalesce(sum(amount), 0) from public.expenses
                           where company_id = p_company_id and branch_id is null and status = 'RECORDED' and occurred_on >= v_m0),
    'daily', coalesce((
      select jsonb_agg(jsonb_build_object('date', d, 'revenue', rev, 'profit', pro) order by d)
        from (select business_date as d, sum(net_revenue) as rev, sum(gross_profit) as pro
                from private.daily_finance_all(p_company_id, v_today - 29, v_today) group by business_date) x), '[]'::jsonb),
    'monthly', coalesce((
      select jsonb_agg(jsonb_build_object('month', to_char(m, 'YYYY-MM'), 'revenue', rev, 'profit', pro) order by m)
        from (select date_trunc('month', business_date) as m, sum(net_revenue) as rev, sum(gross_profit) as pro
                from private.daily_finance_all(p_company_id, (v_m0 - interval '11 months')::date, v_today)
               group by 1) x), '[]'::jsonb),
    'branches', coalesce((
      select jsonb_agg(jsonb_build_object(
        'branch_id', b.id, 'branch_name', b.name, 'revenue', x.rev, 'expenses', x.exp, 'commission', x.com, 'profit', x.pro,
        'outstanding', (select coalesce(sum(total - paid_amount), 0) from public.invoices
                         where branch_id = b.id and status in ('ISSUED', 'PARTIALLY_PAID')),
        'customers', (select count(distinct o.customer_id) from public.service_orders o
                       where o.branch_id = b.id and o.business_date >= v_m0 and o.status <> 'CANCELLED'),
        'orders', (select count(*) from public.service_orders o
                    where o.branch_id = b.id and o.business_date >= v_m0 and o.status <> 'CANCELLED'),
        'walk_ins', (select count(*) from public.service_orders o
                      where o.branch_id = b.id and o.business_date >= v_m0 and o.status <> 'CANCELLED' and o.channel = 'WALK_IN'),
        'bookings', (select count(*) from public.bookings bk
                      where bk.branch_id = b.id and bk.starts_at >= (v_m0::timestamp at time zone 'Asia/Bangkok')
                        and bk.status not in ('CANCELLED', 'EXPIRED'))
      ) order by b.sort_order, b.name)
        from public.branches b
        join lateral (select sum(net_revenue) as rev, sum(expenses) as exp, sum(commission_cost) as com, sum(gross_profit) as pro
                        from private.daily_finance_all(p_company_id, v_m0, v_today) f where f.branch_id = b.id) x on true
       where b.company_id = p_company_id), '[]'::jsonb),
    'actions', jsonb_build_object(
      'sessions_pending', (select count(*) from public.pos_sessions where company_id = p_company_id and review_status = 'PENDING'),
      'closings_pending', (select count(*) from public.branch_daily_closings where company_id = p_company_id and status = 'SUBMITTED'),
      'expense_void_requests', (select count(*) from public.expenses
                                 where company_id = p_company_id and status = 'RECORDED' and void_requested_at is not null),
      'large_expenses_month', (select count(*) from public.expenses
                                where company_id = p_company_id and status = 'RECORDED' and is_large and occurred_on >= v_m0),
      'unpaid_commission', (select coalesce(sum(amount), 0) from public.commissions
                             where company_id = p_company_id and status = 'ACCRUED')
                           + (select coalesce(sum(amount), 0) from public.commission_adjustments
                               where company_id = p_company_id and status = 'OPEN'),
      'deposits_to_refund', (select count(*) from public.bookings
                              where company_id = p_company_id and deposit_status = 'REFUND_PENDING'))
  );
end;
$$;
