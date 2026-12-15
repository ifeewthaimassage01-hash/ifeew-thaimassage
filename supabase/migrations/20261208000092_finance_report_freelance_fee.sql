-- 092 — รายงานการเงิน: "รายจ่าย" รวมค่าแรงหมอวิ่งด้วย (กำไรเบื้องต้นหักค่าแรงหมอวิ่งแล้ว)
--   เดิมค่าแรงหมอวิ่งไม่อยู่ในรายงานนี้ (มีเฉพาะสรุปเงินบนแดชบอร์ด) ทำให้กำไรสูงกว่าจริง
--   แก้เฉพาะ finance_report — daily_finance ไม่แตะ เพราะสรุปแดชบอร์ดบวกค่าแรงหมอวิ่งแยกเองอยู่แล้ว
--   ฟิลด์ใหม่ freelance_fee = ส่วนของค่าแรงหมอวิ่งที่รวมอยู่ใน expenses

create or replace function public.finance_report(
  p_company_id uuid,
  p_branch_id  uuid,
  p_from       date,
  p_to         date,
  p_group      text      -- DAY | MONTH | YEAR
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not private.is_company_owner(p_company_id) then
    raise exception 'ไม่มีสิทธิ์' using errcode = 'insufficient_privilege';
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 1100 then
    raise exception 'ช่วงวันที่ไม่ถูกต้อง (ไม่เกิน 3 ปี)' using errcode = 'invalid_parameter_value';
  end if;
  if p_group not in ('DAY', 'MONTH', 'YEAR') then
    raise exception 'รูปแบบการสรุปไม่ถูกต้อง' using errcode = 'invalid_parameter_value';
  end if;
  perform private.sync_commissions(p_company_id);

  return jsonb_build_object(
    'rows', coalesce((
      select jsonb_agg(r order by r ->> 'period', r ->> 'branch_name')
        from (
          select jsonb_build_object(
            'period', to_char(date_trunc(lower(p_group), f.business_date), case p_group when 'DAY' then 'YYYY-MM-DD'
                                                                                 when 'MONTH' then 'YYYY-MM' else 'YYYY' end),
            'branch_id', f.branch_id, 'branch_name', b.name,
            'cash_sales', sum(f.cash_sales), 'transfer_sales', sum(f.transfer_sales), 'qr_sales', sum(f.qr_sales),
            'deposit_applied', sum(f.deposit_applied), 'refunds', sum(f.refunds),
            'forfeited_deposits', sum(f.forfeited_deposits), 'net_revenue', sum(f.net_revenue),
            'expenses', sum(f.expenses + f.walkin_fee), 'freelance_fee', sum(f.walkin_fee),
            'commission_cost', sum(f.commission_cost), 'gross_profit', sum(f.gross_profit - f.walkin_fee)
          ) as r
            from (
              select d.*, coalesce(w.fee, 0) as walkin_fee
                from private.daily_finance(p_company_id, p_from, p_to) d
                left join (
                  -- ค่าแรงหมอวิ่ง (กรอกชื่อ ไม่มีบัญชี): นับเมื่อให้บริการเสร็จ ตามหมอคนสุดท้ายของคิว (เหมือนสรุปเงินแดชบอร์ด)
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
                ) w on w.d = d.business_date and w.branch_id = d.branch_id
            ) f
            join public.branches b on b.id = f.branch_id
           where p_branch_id is null or f.branch_id = p_branch_id
           group by date_trunc(lower(p_group), f.business_date), f.branch_id, b.name
        ) z), '[]'::jsonb),
    -- รายจ่ายสำนักงานใหญ่ / ปรับค่ามือที่ไม่ระบุสาขา (รวมเฉพาะรายงานทุกสาขา)
    'hq_expenses', case when p_branch_id is null then (
       select coalesce(sum(amount), 0) from public.expenses
        where company_id = p_company_id and branch_id is null and status = 'RECORDED' and occurred_on between p_from and p_to)
       else 0 end,
    'hq_commission_adjustments', case when p_branch_id is null then (
       select coalesce(sum(amount), 0) from public.commission_adjustments
        where company_id = p_company_id and branch_id is null and business_date between p_from and p_to)
       else 0 end,
    'daily_adjustments', (
       select coalesce(sum(adjustment_amount), 0) from public.branch_daily_closings
        where company_id = p_company_id and status = 'APPROVED' and business_date between p_from and p_to
          and (p_branch_id is null or branch_id = p_branch_id)),
    'outstanding', (
       select coalesce(sum(total - paid_amount), 0) from public.invoices
        where company_id = p_company_id and status in ('ISSUED', 'PARTIALLY_PAID')
          and (p_branch_id is null or branch_id = p_branch_id))
  );
end;
$$;
