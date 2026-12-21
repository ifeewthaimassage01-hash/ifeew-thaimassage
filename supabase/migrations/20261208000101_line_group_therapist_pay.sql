-- =============================================================================
-- 101 — ส่งค่าแรงหมอของวันเข้ากลุ่ม LINE พนักงาน แยกหมอประจำ / หมอวิ่ง
--   ส่งอัตโนมัติ: pg_cron ทุก 5 นาที → private.line_pay_tick → push_outbox 'THERAPIST_PAY' (ref_date)
--            หนึ่งแถวต่อขอบเขตของกลุ่ม (เฉพาะสาขา / ทุกสาขา) → push-dispatch → push_claim
--   เวลาส่ง < 12:00 = ของเมื่อวาน · ตั้งแต่ 12:00 = ของวันนี้ · ค่าเริ่มต้น: ปิด
--   จ่ายหมอ = ค่าแรง + ประกันมือ + รายการปรับ + ทิป + ค่าน้ำมัน (ตรงกับช่องหมอในรายงานการเงิน)
-- =============================================================================

alter table private.line_settings
  add column pay_enabled   boolean not null default false,
  add column pay_time      time not null default '23:30',
  add column pay_last_date date;

alter table private.push_outbox drop constraint push_outbox_event_check;
alter table private.push_outbox add constraint push_outbox_event_check
  check (event in ('NEW_BOOKING', 'DEPOSIT_SLIP', 'DEPOSIT_REVIEWED', 'BOOKING_CANCELLED', 'WALK_IN', 'SERVICE_DONE',
                   'BOOKING_REMINDER', 'DAILY_SUMMARY', 'THERAPIST_PAY'));

-- ค่าแรงหมอไม่มีรายการอ้างอิง และกลุ่มที่รับทุกสาขาไม่มี branch_id (ต่อจาก migration 079)
alter table private.push_outbox drop constraint push_outbox_refs_chk;
alter table private.push_outbox add constraint push_outbox_refs_chk
  check (event in ('DAILY_SUMMARY', 'THERAPIST_PAY') or (branch_id is not null and ref_id is not null));

create or replace function private.line_pay_data(p_company_id uuid, p_branch_id uuid, p_date date)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_out jsonb;
begin
  perform private.sync_commissions(p_company_id);

  with work as (
    select a.employee_id, count(distinct a.queue_item_id) as services
      from public.service_assignments a
      join public.queue_items q on q.id = a.queue_item_id
     where a.company_id = p_company_id and a.employee_id is not null
       and (p_branch_id is null or a.branch_id = p_branch_id)
       and a.status = 'COMPLETED' and q.status = 'COMPLETED' and q.queue_date = p_date
     group by a.employee_id
  ),
  cm as (
    select c.employee_id,
           sum(c.amount) filter (where c.kind = 'SERVICE') as fee,
           sum(c.amount) filter (where c.kind = 'GUARANTEE') as guarantee
      from public.commissions c
     where c.company_id = p_company_id and c.status <> 'VOID'
       and (p_branch_id is null or c.branch_id = p_branch_id) and c.business_date = p_date
     group by c.employee_id
  ),
  adj as (
    select j.employee_id, sum(j.amount) as amount
      from public.commission_adjustments j
     where j.company_id = p_company_id
       and (p_branch_id is null or j.branch_id = p_branch_id) and j.business_date = p_date
     group by j.employee_id
  ),
  tp as (
    select t.employee_id, sum(t.amount) as tips
      from public.tips t
     where t.company_id = p_company_id
       and (p_branch_id is null or t.branch_id = p_branch_id) and t.status <> 'VOID'
       and (t.created_at at time zone 'Asia/Bangkok')::date = p_date
     group by t.employee_id
  ),
  ids as (
    select employee_id from work union select employee_id from cm
    union select employee_id from adj union select employee_id from tp
  ),
  people as (
    select false as freelance, e.nickname as name, coalesce(w.services, 0) as services,
           coalesce(cm.fee, 0) as fee, coalesce(cm.guarantee, 0) as guarantee,
           coalesce(adj.amount, 0) as adjustments, coalesce(tp.tips, 0) as tips, 0::numeric as fuel
      from ids
      join public.employees e on e.id = ids.employee_id
      left join work w on w.employee_id = ids.employee_id
      left join cm on cm.employee_id = ids.employee_id
      left join adj on adj.employee_id = ids.employee_id
      left join tp on tp.employee_id = ids.employee_id
    union all
    -- หมอวิ่ง: คิวที่เสร็จ (ออเดอร์ไม่ถูกยกเลิก) ที่หมอคนสุดท้ายเป็นหมอวิ่ง · ค่าน้ำมันจากรายจ่ายที่ผูกกับงาน
    select true, la.freelance_name, count(*), coalesce(sum(i.therapist_fee), 0), 0, 0, 0, coalesce(sum(x.amount), 0)
      from public.queue_items q
      join public.service_order_items i on i.id = q.service_order_item_id
      join public.service_orders so on so.id = i.service_order_id and so.status <> 'CANCELLED'
      join lateral (
        select sa.freelance_name, sa.fuel_expense_id from public.service_assignments sa
         where sa.queue_item_id = q.id and sa.status <> 'CANCELLED' order by sa.assigned_at desc limit 1) la on true
      left join public.expenses x on x.id = la.fuel_expense_id and x.status = 'RECORDED'
     where q.company_id = p_company_id and (p_branch_id is null or q.branch_id = p_branch_id)
       and q.status = 'COMPLETED' and q.queue_date = p_date and la.freelance_name is not null
     group by la.freelance_name
  ),
  shown as (
    select p.*, p.fee + p.guarantee + p.adjustments + p.tips + p.fuel as total
      from people p
     where p.services > 0 or p.fee + p.guarantee + p.adjustments + p.tips + p.fuel <> 0
  )
  select jsonb_build_object(
           'regular', coalesce(jsonb_agg(to_jsonb(s) - 'freelance' order by s.total desc, s.name) filter (where not s.freelance), '[]'::jsonb),
           'freelance', coalesce(jsonb_agg(to_jsonb(s) - 'freelance' order by s.total desc, s.name) filter (where s.freelance), '[]'::jsonb),
           'regular_total', coalesce(sum(s.total) filter (where not s.freelance), 0),
           'freelance_total', coalesce(sum(s.total) filter (where s.freelance), 0),
           'total', coalesce(sum(s.total), 0),
           'people', count(*))
    into v_out
    from shown s;

  return v_out || jsonb_build_object('date', p_date, 'date_label', to_char(p_date, 'DD/MM/YYYY'));
end;
$$;
revoke all on function private.line_pay_data(uuid, uuid, date) from public;

-- ข้อความสำรอง (ใช้เมื่อ LINE ไม่รับการ์ด)
create or replace function private.line_pay_text(p jsonb, p_title text)
returns text
language sql
immutable
set search_path = ''
as $$
  select concat_ws(E'\n',
    '💆 ' || p_title || coalesce(' · ' || (p->>'branch_name'), ''),
    case when jsonb_array_length(p->'regular') > 0 then
      E'\nหมอประจำ ' || private.line_baht((p->>'regular_total')::numeric) || E'\n' ||
      (select string_agg((x->>'name') || ' ' || private.line_baht((x->>'total')::numeric) || ' (' || (x->>'services') || ' งาน)', E'\n')
         from jsonb_array_elements(p->'regular') x) end,
    case when jsonb_array_length(p->'freelance') > 0 then
      E'\nหมอวิ่ง ' || private.line_baht((p->>'freelance_total')::numeric) || E'\n' ||
      (select string_agg((x->>'name') || ' ' || private.line_baht((x->>'total')::numeric) || ' (' || (x->>'services') || ' งาน)', E'\n')
         from jsonb_array_elements(p->'freelance') x) end,
    E'\nรวมจ่ายหมอ ' || private.line_baht((p->>'total')::numeric));
$$;
revoke all on function private.line_pay_text(jsonb, text) from public;

-- เข้าคิวส่งของวันที่กำหนด · คืนจำนวนการ์ดที่เข้าคิว (ขอบเขตที่ไม่มีใครทำงานจะข้าม)
create or replace function private.line_pay_enqueue(p_company_id uuid, p_date date)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  r     record;
  v_id  uuid;
  v_url text;
  v_n   integer := 0;
begin
  select dispatch_url into v_url from private.push_config;
  for r in select distinct g.branch_id from private.line_groups g where g.company_id = p_company_id
  loop
    if (private.line_pay_data(p_company_id, r.branch_id, p_date)->>'people')::int = 0 then
      continue;
    end if;
    insert into private.push_outbox (event, company_id, branch_id, ref_id, actor_id, ref_date)
    values ('THERAPIST_PAY', p_company_id, r.branch_id, null, null, p_date)
    returning id into v_id;
    perform net.http_post(
      url := v_url,
      body := jsonb_build_object('id', v_id),
      headers := '{"Content-Type": "application/json"}'::jsonb,
      timeout_milliseconds := 10000
    );
    v_n := v_n + 1;
  end loop;
  return v_n;
end;
$$;
revoke all on function private.line_pay_enqueue(uuid, date) from public;

create or replace function private.line_pay_tick()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  r        record;
  v_now    timestamp;
  v_target date;
begin
  for r in
    select ls.company_id, ls.pay_time, ls.pay_last_date, coalesce(s.timezone, 'Asia/Bangkok') as tz
      from private.line_settings ls
      left join public.company_settings s on s.company_id = ls.company_id
     where ls.pay_enabled and ls.access_token_secret_id is not null
     for update of ls skip locked
  loop
    v_now := now() at time zone r.tz;
    if v_now::time < r.pay_time then
      continue;
    end if;
    v_target := case when r.pay_time < '12:00' then v_now::date - 1 else v_now::date end;
    if r.pay_last_date is not null and r.pay_last_date >= v_target then
      continue;
    end if;
    begin
      perform private.line_pay_enqueue(r.company_id, v_target);
      update private.line_settings set pay_last_date = v_target where company_id = r.company_id;
    exception when others then
      -- ไม่บันทึกว่าส่งแล้ว → รอบถัดไป (5 นาที) ลองใหม่
      raise warning 'line_pay_tick %: %', r.company_id, sqlerrm;
    end;
  end loop;
end;
$$;
revoke all on function private.line_pay_tick() from public;

select cron.unschedule('line-therapist-pay') where exists (select 1 from cron.job where jobname = 'line-therapist-pay');
select cron.schedule('line-therapist-pay', '*/5 * * * *', 'select private.line_pay_tick()');

-- -----------------------------------------------------------------------------
-- หน้าตั้งค่า LINE OA (เจ้าของร้าน)
-- -----------------------------------------------------------------------------
create or replace function public.line_pay_get(p_company_id uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  s private.line_settings;
begin
  if not private.is_company_owner(p_company_id) then
    raise exception 'เฉพาะเจ้าของร้าน' using errcode = 'insufficient_privilege';
  end if;
  select * into s from private.line_settings where company_id = p_company_id;
  return jsonb_build_object(
    'enabled', coalesce(s.pay_enabled, false),
    'time', to_char(coalesce(s.pay_time, '23:30'), 'HH24:MI'),
    'last_date', s.pay_last_date,
    'groups', (select count(*) from private.line_groups g where g.company_id = p_company_id)
  );
end;
$$;

create or replace function public.line_pay_save(p_company_id uuid, p_enabled boolean, p_time text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not private.is_company_owner(p_company_id) then
    raise exception 'เฉพาะเจ้าของร้าน' using errcode = 'insufficient_privilege';
  end if;
  if p_time !~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' then
    raise exception 'เวลาไม่ถูกต้อง' using errcode = 'invalid_parameter_value';
  end if;
  insert into private.line_settings (company_id) values (p_company_id) on conflict do nothing;
  update private.line_settings
     set pay_enabled = coalesce(p_enabled, false), pay_time = p_time::time, updated_at = now(), updated_by = auth.uid()
   where company_id = p_company_id;
end;
$$;

create or replace function public.line_pay_send_now(p_company_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_tz text;
begin
  if not private.is_company_owner(p_company_id) then
    raise exception 'เฉพาะเจ้าของร้าน' using errcode = 'insufficient_privilege';
  end if;
  if not exists (select 1 from private.line_groups where company_id = p_company_id) then
    raise exception 'ยังไม่ได้เชื่อมกลุ่ม LINE' using errcode = 'check_violation';
  end if;
  select coalesce(s.timezone, 'Asia/Bangkok') into v_tz from public.company_settings s where s.company_id = p_company_id;
  if private.line_pay_enqueue(p_company_id, (now() at time zone coalesce(v_tz, 'Asia/Bangkok'))::date) = 0 then
    raise exception 'วันนี้ยังไม่มีหมอทำงาน จึงยังไม่มีค่าแรงให้ส่ง' using errcode = 'check_violation';
  end if;
end;
$$;

revoke all on function public.line_pay_get(uuid) from public, anon;
revoke all on function public.line_pay_save(uuid, boolean, text) from public, anon;
revoke all on function public.line_pay_send_now(uuid) from public, anon;
grant execute on function public.line_pay_get(uuid) to authenticated;
grant execute on function public.line_pay_save(uuid, boolean, text) to authenticated;
grant execute on function public.line_pay_send_now(uuid) to authenticated;

-- push_claim: เหมือน migration 077 + THERAPIST_PAY
create or replace function public.push_claim(p_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  o         private.push_outbox;
  ls        private.line_settings;
  v_title   text;
  v_body    text;
  v_url     text;
  v_branch  text;
  r         record;
  -- การจองที่ต้องมัดจำ: ยังไม่ส่งเข้ากลุ่ม LINE ตอนจอง (รอส่งพร้อมสลิป)
  v_line_skip boolean := false;
  v_review    text;
  v_summary   jsonb;
  v_pay       jsonb;
  v_to        jsonb;
begin
  update private.push_outbox
     set claimed_at = now()
   where id = p_id and claimed_at is null and created_at > now() - interval '15 minutes'
  returning * into o;
  if o.id is null then
    return null;
  end if;
  select * into ls from private.line_settings where company_id = o.company_id;

  -- เตือนลูกค้าก่อนถึงนัด: ส่ง LINE หาลูกค้าคนเดียว ไม่มี Web Push
  if o.event = 'BOOKING_REMINDER' then
    select rcp.line_user_id into r from private.booking_line_recipients rcp where rcp.booking_id = o.ref_id;
    if r.line_user_id is null then
      return null;
    end if;
    return jsonb_build_object(
      'company_id', o.company_id,
      'title', 'แจ้งเตือนนัดหมาย', 'body', '', 'url', '', 'tag', 'reminder-' || o.ref_id,
      'subscriptions', '[]'::jsonb,
      'line_to', jsonb_build_array(r.line_user_id),
      'line_text', private.line_booking_text(o.ref_id, 'REMINDER')
                   || coalesce(E'\n\nตรวจสอบการจอง ' || ls.customer_url || '/check-booking', ''),
      'line_flex', jsonb_build_object(
        'kind', 'reminder',
        'booking', private.line_booking_data(o.ref_id),
        'link', ls.customer_url || '/check-booking')
    );
  end if;

  -- สรุปรายวัน: ส่ง LINE หาเจ้าของร้านคนเดียว ไม่มี Web Push (migration 077)
  if o.event = 'DAILY_SUMMARY' then
    if ls.owner_line_user_id is null then
      return null;
    end if;
    v_summary := private.line_daily_summary_data(o.company_id, coalesce(o.ref_date, (o.created_at at time zone 'Asia/Bangkok')::date))
                 || jsonb_build_object('company_name', (select name from public.companies where id = o.company_id));
    v_title := 'สรุปประจำวัน ' || (v_summary->>'date_label');
    return jsonb_build_object(
      'company_id', o.company_id,
      'title', v_title, 'body', '', 'url', '', 'tag', 'summary-' || (v_summary->>'date'),
      'subscriptions', '[]'::jsonb,
      'line_to', jsonb_build_array(ls.owner_line_user_id),
      'line_text', private.line_daily_summary_text(v_summary, v_title),
      'line_flex', jsonb_build_object('kind', 'summary', 'summary', v_summary, 'link', ls.staff_url)
    );
  end if;

  select b.name into v_branch from public.branches b where b.id = o.branch_id;

  -- ค่าแรงหมอของวัน: ส่งเข้ากลุ่ม LINE ของขอบเขตนั้น (branch_id ว่าง = กลุ่มที่รับทุกสาขา) ไม่มี Web Push
  if o.event = 'THERAPIST_PAY' then
    select jsonb_agg(g.group_id) into v_to from private.line_groups g
     where g.company_id = o.company_id and g.branch_id is not distinct from o.branch_id;
    if v_to is null then
      return null;
    end if;
    v_pay := private.line_pay_data(o.company_id, o.branch_id, coalesce(o.ref_date, (o.created_at at time zone 'Asia/Bangkok')::date))
             || jsonb_build_object('branch_name', v_branch,
                                   'company_name', (select name from public.companies where id = o.company_id));
    v_title := 'ค่าแรงหมอ ' || (v_pay->>'date_label');
    return jsonb_build_object(
      'company_id', o.company_id,
      'title', v_title, 'body', '', 'url', '', 'tag', 'pay-' || (v_pay->>'date'),
      'subscriptions', '[]'::jsonb,
      'line_to', v_to,
      'line_text', private.line_pay_text(v_pay, v_title),
      'line_flex', jsonb_build_object('kind', 'therapist_pay', 'pay', v_pay)
    );
  end if;

  if o.event in ('NEW_BOOKING', 'BOOKING_CANCELLED') then
    select bk.starts_at, bk.items_count, bk.total_amount, bk.deposit_required, c.first_name
      into r
      from public.bookings bk join public.customers c on c.id = bk.customer_id
     where bk.id = o.ref_id;
    v_line_skip := o.event = 'NEW_BOOKING' and coalesce(r.deposit_required, 0) > 0;
    if o.event = 'NEW_BOOKING' then
      v_title := 'การจองใหม่';
      v_body := format('คุณ%s · %s น. · %s คน · ฿%s',
        r.first_name, to_char(r.starts_at at time zone 'Asia/Bangkok', 'DD/MM HH24:MI'),
        r.items_count, to_char(r.total_amount, 'FM999,999,990'));
    else
      v_title := 'ลูกค้ายกเลิกการจอง';
      v_body := format('คุณ%s · นัด %s น.', r.first_name, to_char(r.starts_at at time zone 'Asia/Bangkok', 'DD/MM HH24:MI'));
    end if;
    v_url := '/bookings';

  elsif o.event = 'DEPOSIT_SLIP' then
    select d.amount, bk.starts_at, bk.items_count, bk.total_amount, c.first_name
      into r
      from public.booking_deposits d
      join public.bookings bk on bk.id = d.booking_id
      join public.customers c on c.id = bk.customer_id
     where d.id = o.ref_id;
    -- การจองที่ต้องมัดจำส่งเข้ากลุ่มครั้งเดียวตอนนี้: รายละเอียดการจอง + สลิป
    v_title := 'จองใหม่ · สลิปรอตรวจ';
    v_body := format('คุณ%s · %s น. · %s คน · ฿%s · มัดจำ ฿%s รอตรวจสลิป',
      r.first_name, to_char(r.starts_at at time zone 'Asia/Bangkok', 'DD/MM HH24:MI'),
      r.items_count, to_char(r.total_amount, 'FM999,999,990'), to_char(r.amount, 'FM999,999,990'));
    v_url := '/bookings';

  elsif o.event = 'DEPOSIT_REVIEWED' then
    select d.status, d.verification_source, d.amount, bk.starts_at, c.first_name,
           coalesce(nullif(trim(p.display_name), ''), 'พนักงาน') as reviewer
      into r
      from public.booking_deposits d
      join public.bookings bk on bk.id = d.booking_id
      join public.customers c on c.id = bk.customer_id
      left join public.profiles p on p.id = d.reviewed_by
     where d.id = o.ref_id;
    if r.status = 'VERIFIED' then
      v_title := 'สลิปผ่าน · ยืนยันการจองแล้ว';
      v_review := case when r.verification_source = 'AUTO' then 'ตรวจอัตโนมัติ' else 'ตรวจโดย ' || r.reviewer end;
    else
      v_title := 'สลิปไม่ผ่าน · ยกเลิกการจองแล้ว';
      v_review := 'ตรวจโดย ' || r.reviewer;
    end if;
    v_body := format('คุณ%s · นัด %s น. · มัดจำ ฿%s · %s',
      r.first_name, to_char(r.starts_at at time zone 'Asia/Bangkok', 'DD/MM HH24:MI'), to_char(r.amount, 'FM999,999,990'), v_review);
    v_url := '/bookings';

  elsif o.event = 'WALK_IN' then
    select count(*) as n, string_agg(i.service_name || ' ' || i.duration_minutes || ' นาที', ', ' order by i.created_at) as items
      into r
      from public.service_order_items i
     where i.service_order_id = o.ref_id and i.status = 'ACTIVE';
    v_title := 'รับลูกค้าหน้าร้าน';
    v_body := case when r.n > 0 then format('%s คน · %s', r.n, r.items) else 'มีลูกค้าหน้าร้านเข้ามาใหม่' end;
    v_url := '/queue';

  elsif o.event = 'SERVICE_DONE' then
    select q.queue_number, i.service_name, i.duration_minutes,
           (select e.nickname from public.service_assignments a join public.employees e on e.id = a.employee_id
             where a.queue_item_id = q.id and a.status <> 'CANCELLED' order by a.assigned_at desc limit 1) as therapist
      into r
      from public.queue_items q join public.service_order_items i on i.id = q.service_order_item_id
     where q.id = o.ref_id;
    v_title := 'บริการเสร็จแล้ว';
    v_body := format('คิว %s · %s %s นาที%s · รอชำระเงิน',
      lpad(r.queue_number::text, 3, '0'), r.service_name, r.duration_minutes,
      coalesce(' · หมอ' || r.therapist, ''));
    v_url := '/payments';
  end if;

  if v_branch is not null then
    v_title := v_title || ' · ' || v_branch;
  end if;

  return jsonb_build_object(
    'company_id', o.company_id,
    'title', v_title,
    'body', v_body,
    'url', v_url,
    'tag', lower(o.event) || '-' || o.ref_id,
    'subscriptions', coalesce((
      select jsonb_agg(jsonb_build_object('endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth))
        from public.push_subscriptions s
       where s.company_id = o.company_id
         and (s.branch_id is null or s.branch_id = o.branch_id)
         and (o.actor_id is null or s.user_id <> o.actor_id) -- คนที่ทำรายการเองไม่ต้องได้แจ้งเตือน
    ), '[]'::jsonb),
    'line_to', case when not v_line_skip
                         and o.event = any (coalesce(ls.group_events, array[]::text[]))
                    then coalesce((
      select jsonb_agg(g.group_id)
        from private.line_groups g
       where g.company_id = o.company_id and (g.branch_id is null or g.branch_id = o.branch_id)
    ), '[]'::jsonb) else '[]'::jsonb end,
    'line_text', '🔔 ' || v_title || E'\n' || v_body || coalesce(E'\n' || ls.staff_url || v_url, ''),
    'line_flex', jsonb_build_object(
      'kind', 'staff',
      'event', o.event,
      'title', v_title,
      'body', v_body,
      'link', ls.staff_url || v_url,
      'booking', case
        when o.event in ('NEW_BOOKING', 'BOOKING_CANCELLED') then private.line_booking_data(o.ref_id)
        when o.event in ('DEPOSIT_SLIP', 'DEPOSIT_REVIEWED') then private.line_booking_data((select d.booking_id from public.booking_deposits d where d.id = o.ref_id))
      end,
      'review', v_review,
      'review_ok', case when o.event = 'DEPOSIT_REVIEWED' then v_title like 'สลิปผ่าน%' end,
      'slip_amount', case when o.event in ('DEPOSIT_SLIP', 'DEPOSIT_REVIEWED') then (select d.amount from public.booking_deposits d where d.id = o.ref_id) end)
  );
end;
$$;
