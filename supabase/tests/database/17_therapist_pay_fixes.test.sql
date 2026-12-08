-- ค่าแรงหมอ: บิลที่ไม่ได้จ่าย/ถูก Void ต้องไม่ทำให้ได้ต่ำกว่าประกันมือ และออกบิลใหม่แล้วค่ามือต้องกลับมา
begin;
create extension if not exists pgtap with schema extensions;

select plan(8);

-- เวลาเปิดร้านครอบตอนนี้
update public.branch_holidays set is_active = false;
update public.branch_opening_hours
   set is_closed = false,
       opens_at = case when extract(hour from now() at time zone 'Asia/Bangkok') < 1 then time '00:00'
                       else date_trunc('minute', (now() at time zone 'Asia/Bangkok') - interval '1 hour')::time end,
       closes_at = case when extract(hour from now() at time zone 'Asia/Bangkok') < 1 then time '23:59'
                       else date_trunc('minute', (now() at time zone 'Asia/Bangkok') - interval '61 minutes')::time end;

create temporary table t (k text primary key, v text) on commit drop;
grant all on t to authenticated, anon, service_role;
insert into t select 'thai60', o.id::text from public.branch_service_options o
  join public.branch_services bs on bs.id = o.branch_service_id
 where bs.branch_id = '30000000-0000-4000-8000-000000000001'
   and bs.service_id = '51000000-0000-4000-8000-000000000001' and o.duration_minutes = 60;
insert into t select 'bd', business_date::text
  from private.branch_window_at('30000000-0000-4000-8000-000000000001', now());
create or replace function pg_temp.v(p_key text) returns text language sql as $$ select v from t where k = p_key $$;
create or replace function pg_temp.j(p_key text) returns jsonb language sql as $$ select v::jsonb from t where k = p_key $$;
create or replace function pg_temp.put(p_key text, p_val text) returns text language sql as $$
  insert into t values (p_key, p_val) on conflict (k) do update set v = excluded.v returning v
$$;
create or replace function pg_temp.as_user(p_sub text, p_aal text default 'aal1') returns void language sql as $$
  select set_config('request.jwt.claims',
    json_build_object('sub', p_sub, 'role', 'authenticated', 'aal', p_aal)::text, true)::text;
  select null::void;
$$;
create or replace function pg_temp.owner_step_up() returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object(
    'sub', '10000000-0000-4000-8000-000000000001', 'role', 'authenticated', 'aal', 'aal2',
    'amr', json_build_array(json_build_object('method', 'totp', 'timestamp', extract(epoch from now())::bigint))
  )::text, true)::text;
  select null::void;
$$;
-- ค่าแรงของนภาวันนี้ (หลัง sync): ค่ามือ / เงินเติมประกัน
create or replace function pg_temp.pay(p_kind text) returns numeric language plpgsql as $$
begin
  perform private.sync_commissions('20000000-0000-4000-8000-000000000001');
  return (select coalesce(sum(amount), 0) from public.commissions
           where employee_id = '40000000-0000-4000-8000-000000000002' and kind = p_kind and status <> 'VOID'
             and business_date = (select v from t where k = 'bd')::date);
end;
$$;

-- นภา: ประกันมือ 500 บาท/วัน แล้วเช็คชื่อเข้างาน
insert into public.employee_guarantee_rates (company_id, employee_id, daily_amount, effective_from, reason)
values ('20000000-0000-4000-8000-000000000001', '40000000-0000-4000-8000-000000000002', 500, '2026-01-01', 'ทดสอบ');
select pg_temp.as_user('10000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.attendance_clock('30000000-0000-4000-8000-000000000001', 'CLOCK_IN');
select public.pos_open_session('30000000-0000-4000-8000-000000000001', 500, null);

-- ---------------------------------------------------------------------------
-- 1) งานจบ แต่บิลยังไม่จ่าย แล้วถูก Void ก่อน sync
-- ---------------------------------------------------------------------------
select pg_temp.put('o1', public.pos_create_walkin('30000000-0000-4000-8000-000000000001', null,
  (public.pos_available_starts('30000000-0000-4000-8000-000000000001', array[pg_temp.v('thai60')::uuid]) -> 0 ->> 'starts_at')::timestamptz,
  array[pg_temp.v('thai60')::uuid], null, 'p17-walkin-0000000001')::text);
select pg_temp.put('q1', pg_temp.j('o1') -> 'items' -> 0 ->> 'queue_id');
select public.queue_call(pg_temp.v('q1')::uuid, '40000000-0000-4000-8000-000000000002');
select public.queue_accept(pg_temp.v('q1')::uuid);
select public.queue_start(pg_temp.v('q1')::uuid);
select public.queue_complete(pg_temp.v('q1')::uuid);
select pg_temp.put('i1', public.pos_issue_invoice(
  (public.pos_create_invoice((pg_temp.j('o1') ->> 'order_id')::uuid) ->> 'invoice_id')::uuid)::text);
reset role;
select is(pg_temp.pay('SERVICE') + pg_temp.pay('GUARANTEE'), 500::numeric, 'บิลยังไม่จ่าย: ได้ไม่ต่ำกว่าประกัน 500');
set local role authenticated;
select public.pos_void_invoice((pg_temp.j('i1') ->> 'invoice_id')::uuid, 'ออกบิลผิด', 'p17-void-00000000001');
reset role;
select is(pg_temp.pay('SERVICE') + pg_temp.pay('GUARANTEE'), 500::numeric, 'บิลถูก Void: ได้ไม่ต่ำกว่าประกัน 500');

-- ---------------------------------------------------------------------------
-- 2) บิลกลุ่ม (มีคนยังนวดไม่เสร็จ) จ่ายแล้ว → Void → ออกบิลใหม่และจ่าย
-- ---------------------------------------------------------------------------
set local role authenticated;
select pg_temp.put('o2', public.pos_create_walkin('30000000-0000-4000-8000-000000000001', null,
  (public.pos_available_starts('30000000-0000-4000-8000-000000000001',
     array[pg_temp.v('thai60')::uuid, pg_temp.v('thai60')::uuid]) -> 0 ->> 'starts_at')::timestamptz,
  array[pg_temp.v('thai60')::uuid, pg_temp.v('thai60')::uuid], null, 'p17-walkin-0000000002')::text);
select pg_temp.put('q2', pg_temp.j('o2') -> 'items' -> 0 ->> 'queue_id');
select public.queue_call(pg_temp.v('q2')::uuid, '40000000-0000-4000-8000-000000000002');
select public.queue_accept(pg_temp.v('q2')::uuid);
select public.queue_start(pg_temp.v('q2')::uuid);
select public.queue_complete(pg_temp.v('q2')::uuid);
-- อีกคนในกลุ่มกำลังนวดอยู่ (หมอวิ่ง) → Void บิลแล้ว Order ยังเปิด ออกบิลใหม่ได้
select public.queue_call_start((pg_temp.j('o2') -> 'items' -> 1 ->> 'queue_id')::uuid, null, false, 'หมอนอก', false);
select pg_temp.put('i2', public.pos_issue_invoice(
  (public.pos_create_invoice((pg_temp.j('o2') ->> 'order_id')::uuid) ->> 'invoice_id')::uuid)::text);
select public.pos_record_payment((pg_temp.j('i2') ->> 'invoice_id')::uuid, 'CASH',
  (pg_temp.j('i2') ->> 'total')::numeric, null, null, 0, null, 'p17-pay-000000000002');
reset role;
select is(pg_temp.pay('SERVICE'), 120::numeric, 'จ่ายบิลแล้ว: ค่ามือ 120');
select is(pg_temp.pay('GUARANTEE'), 380::numeric, 'จ่ายบิลแล้ว: เติมประกัน 380');
select pg_temp.owner_step_up();
set local role authenticated;
select public.pos_void_invoice((pg_temp.j('i2') ->> 'invoice_id')::uuid, 'ใส่ส่วนลดผิด', 'p17-void-00000000002');
reset role;
select is(pg_temp.pay('SERVICE'), 0::numeric, 'Void บิล: ค่ามือถูกกลับรายการ');
select is(pg_temp.pay('GUARANTEE'), 500::numeric, 'Void บิล: เติมประกันกลับเป็น 500');
select pg_temp.as_user('10000000-0000-4000-8000-000000000002');
set local role authenticated;
select pg_temp.put('i3', public.pos_issue_invoice(
  (public.pos_create_invoice((pg_temp.j('o2') ->> 'order_id')::uuid) ->> 'invoice_id')::uuid)::text);
select public.pos_record_payment((pg_temp.j('i3') ->> 'invoice_id')::uuid, 'CASH',
  (pg_temp.j('i3') ->> 'total')::numeric, null, null, 0, null, 'p17-pay-000000000003');
reset role;
select is(pg_temp.pay('SERVICE'), 120::numeric, 'ออกบิลใหม่และจ่าย: ค่ามือ 120 กลับมา');
select is(pg_temp.pay('GUARANTEE'), 380::numeric, 'ออกบิลใหม่และจ่าย: เติมประกัน 380');

select * from finish();
rollback;
