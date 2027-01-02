-- =============================================================================
-- 109 — แนบรูปได้หลายรูป (สูงสุด 5): สลิปรับเงิน · สลิปมัดจำ · รูปหลักฐานรายจ่าย
--   รูปแรกอยู่คอลัมน์เดิม (slip_path / photo_path) รูปที่เหลืออยู่คอลัมน์ใหม่ — ฟังก์ชันรับเงินเดิมไม่ต้องแก้
--   หนึ่งการรับเงินยังอ้างผลตรวจสลิปแถวเดียว (แถวนั้นถือรูปครบทุกใบ)
-- =============================================================================

alter table public.payment_slip_checks add column if not exists extra_slip_paths text[] not null default '{}'
  check (cardinality(extra_slip_paths) <= 4);
alter table public.booking_deposits add column if not exists extra_slip_paths text[] not null default '{}'
  check (cardinality(extra_slip_paths) <= 4);
alter table public.expenses add column if not exists extra_photo_paths text[] not null default '{}'
  check (cardinality(extra_photo_paths) <= 4);

-- -----------------------------------------------------------------------------
-- สลิปรับเงิน: payment_slip_checks แก้ย้อนหลังไม่ได้ จึงใส่รูปเพิ่มตอน insert
-- -----------------------------------------------------------------------------
create or replace function private.tg_payment_slip_extras()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  v_extra text := nullif(current_setting('app.extra_slips', true), '');
begin
  if v_extra is not null then
    new.extra_slip_paths := array(select jsonb_array_elements_text(v_extra::jsonb));
  end if;
  return new;
end;
$$;
drop trigger if exists payment_slip_checks_extras on public.payment_slip_checks;
create trigger payment_slip_checks_extras before insert on public.payment_slip_checks
  for each row execute function private.tg_payment_slip_extras();

create or replace function public.record_payment_slip_checks(
  p_user_id           uuid,
  p_invoice_id        uuid,
  p_slip_paths        text[],
  p_requested_amount  numeric
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  iv     public.invoices;
  v_out  jsonb;
begin
  select * into iv from public.invoices where id = p_invoice_id;
  if iv.id is null or coalesce(cardinality(p_slip_paths), 0) not between 1 and 5
     or exists (select 1 from unnest(p_slip_paths) as x(path)
                 where x.path is null or char_length(x.path) > 300
                    or (x.path not like 'cloudinary:ifeew/' || iv.company_id || '/' || iv.branch_id || '/%'
                        and x.path not like iv.company_id || '/' || iv.branch_id || '/%')) then
    raise exception 'ตำแหน่งสลิปไม่ถูกต้อง' using errcode = 'invalid_parameter_value';
  end if;
  perform set_config('app.extra_slips', to_jsonb(p_slip_paths[2:])::text, true);
  v_out := public.record_payment_slip_check(p_user_id, p_invoice_id, p_slip_paths[1], p_requested_amount,
                                            'REVIEW', null, null, '{}'::jsonb);
  perform set_config('app.extra_slips', '', true);
  return v_out || jsonb_build_object('slip_paths', to_jsonb(p_slip_paths));
end;
$$;
revoke all on function public.record_payment_slip_checks(uuid, uuid, text[], numeric) from public, anon, authenticated;
grant execute on function public.record_payment_slip_checks(uuid, uuid, text[], numeric) to service_role;

-- -----------------------------------------------------------------------------
-- รูปหลักฐานรายจ่าย: เรียกหลังบันทึก/แก้รายจ่าย (แทนที่รูปเพิ่มทั้งชุด)
--   เจ้าของร้านแก้ได้ตลอด · ผู้บันทึกใส่ได้ครั้งเดียวภายใน 10 นาทีหลังบันทึก
-- -----------------------------------------------------------------------------
create or replace function public.pos_set_expense_extra_photos(p_expense_id uuid, p_paths text[])
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  e public.expenses;
begin
  select * into e from public.expenses where id = p_expense_id for update;
  if e.id is null then
    raise exception 'ไม่พบรายจ่าย' using errcode = 'no_data_found';
  end if;
  if not private.is_company_owner(e.company_id)
     and not (e.recorded_by = auth.uid() and cardinality(e.extra_photo_paths) = 0
              and e.created_at > now() - interval '10 minutes') then
    raise exception 'ไม่มีสิทธิ์' using errcode = 'insufficient_privilege';
  end if;
  if e.status <> 'RECORDED' then
    raise exception 'รายจ่ายที่ยกเลิกแล้วแก้ไม่ได้' using errcode = 'check_violation';
  end if;
  if p_paths is null or cardinality(p_paths) > 4
     or exists (select 1 from unnest(p_paths) as x(path)
                 where x.path is null
                    or split_part(x.path, '/', 1) <> e.company_id::text
                    or split_part(x.path, '/', 2) <> coalesce(e.branch_id::text, 'hq')
                    or not exists (select 1 from storage.objects o where o.bucket_id = 'expense-photos' and o.name = x.path)) then
    raise exception 'รูปหลักฐานไม่ถูกต้อง' using errcode = 'invalid_parameter_value';
  end if;
  update public.expenses set extra_photo_paths = p_paths where id = e.id;
end;
$$;
revoke all on function public.pos_set_expense_extra_photos(uuid, text[]) from public, anon;
grant execute on function public.pos_set_expense_extra_photos(uuid, text[]) to authenticated;

-- รูปเพิ่มของรายจ่ายเจ้าของร้าน ก็เปิดได้เฉพาะเจ้าของร้าน
create or replace function private.can_access_expense_folder(p_name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when split_part(p_name, '/', 2) = 'hq' then private.is_company_owner(private.try_uuid(split_part(p_name, '/', 1)))
    else exists (
      select 1 from public.branches b
       where b.id = private.try_uuid(split_part(p_name, '/', 2))
         and b.company_id = private.try_uuid(split_part(p_name, '/', 1))
         and private.has_branch_access(b.id)
         and (private.is_company_owner(b.company_id)
              or not exists (select 1 from public.expenses x
                              where x.by_owner and (x.photo_path = p_name or p_name = any (x.extra_photo_paths)))))
  end;
$$;

-- -----------------------------------------------------------------------------
-- Statement ร้าน: ส่งรูปครบทุกใบ
-- -----------------------------------------------------------------------------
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
                  limit 1)) as tip,
           -- สลิปของทั้งบิล (บิลเดียวมีหลายบริการ = สลิปชุดเดียวกัน)
           (select jsonb_agg(jsonb_build_object('kind', 'payment', 'path', x.path) order by p.received_at, p.id, x.n)
              from public.payments p
              join public.payment_slip_checks sc on sc.id = p.slip_check_id
              cross join lateral unnest(sc.slip_path || sc.extra_slip_paths) with ordinality as x(path, n)
             where p.invoice_id = iv.id and p.status = 'SUCCESS') as slips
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
           null::text,
           case when e.payment_source <> 'CASH_DRAWER' and e.photo_path is not null
                then (select jsonb_agg(jsonb_build_object('kind', 'expense', 'path', x.path) order by x.n)
                        from unnest(e.photo_path || e.extra_photo_paths) with ordinality as x(path, n)) end
      from public.expenses e
     where e.company_id = p_company_id and e.status = 'RECORDED'
       and (case when p_branch_id is null then true else e.branch_id = p_branch_id end)
       and e.occurred_on between p_from and p_to
    union all
    -- การันตีค่ามือ (เติมให้ถึงขั้นต่ำ) รายหมอ รายวัน
    select c.business_date, null, c.branch_id, 'การันตีค่ามือ · หมอ ' || e.nickname, 0, sum(c.amount), null::text, null::text, null::jsonb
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
           null::text, null::text, null::jsonb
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
           null::text,
           null::jsonb
      from public.payment_refunds r
      join public.invoices iv on iv.id = r.invoice_id
      left join public.pos_sessions s on s.id = r.pos_session_id
     where r.company_id = p_company_id
       and (p_branch_id is null or r.branch_id = p_branch_id)
       and coalesce(s.business_date, (r.refunded_at at time zone v_tz)::date) between p_from and p_to
    union all
    -- มัดจำที่ริบ (ลูกค้าไม่มา/ยกเลิกเกินกำหนด)
    select (b.starts_at at time zone v_tz)::date, b.starts_at, dep.branch_id,
           'ริบมัดจำ · ' || b.booking_code, dep.amount, 0, null::text, null::text,
           case when dep.slip_path is not null
                then (select jsonb_agg(jsonb_build_object('kind', 'deposit', 'path', x.path) order by x.n)
                        from unnest(dep.slip_path || dep.extra_slip_paths) with ordinality as x(path, n)) end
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
           'slips', coalesce(tx.slips, '[]'::jsonb),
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
