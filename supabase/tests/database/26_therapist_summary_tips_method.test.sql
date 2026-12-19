-- ค่าแรงหมอ: ทิปแยกเงินสด / โอน ใน therapist_work_summary
begin;
create extension if not exists pgtap with schema extensions;

select plan(2);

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
select pg_temp.put('napa', '40000000-0000-4000-8000-000000000002');

select pg_temp.as_user('10000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.pos_open_session('30000000-0000-4000-8000-000000000001', 500, null);
select pg_temp.put('o1', public.pos_create_walkin('30000000-0000-4000-8000-000000000001', null,
  (public.pos_available_starts('30000000-0000-4000-8000-000000000001', array[pg_temp.v('thai60')::uuid]) -> 0 ->> 'starts_at')::timestamptz,
  array[pg_temp.v('thai60')::uuid], null, 'p26-walkin-0000000001')::text);
select pg_temp.put('q', pg_temp.j('o1') -> 'items' -> 0 ->> 'queue_id');
select public.queue_call_start(pg_temp.v('q')::uuid, pg_temp.v('napa')::uuid, true);
select public.queue_complete(pg_temp.v('q')::uuid);
select pg_temp.put('i', public.pos_issue_invoice(
  (public.pos_create_invoice((pg_temp.j('o1') ->> 'order_id')::uuid) ->> 'invoice_id')::uuid)::text);
select public.pos_record_payment((pg_temp.j('i') ->> 'invoice_id')::uuid, 'CASH',
  (pg_temp.j('i') ->> 'total')::numeric, null, null, 100, pg_temp.v('napa')::uuid, 'p26-pay-000000000001');
reset role;

-- ทิปโอนอีกรายการ (ใส่ตรง ๆ: ทดสอบเฉพาะการแยกยอดในสรุป)
insert into public.tips (company_id, branch_id, invoice_id, payment_id, employee_id, pos_session_id, method, amount)
select company_id, branch_id, invoice_id, payment_id, employee_id, pos_session_id, 'BANK_TRANSFER', 40
  from public.tips where employee_id = pg_temp.v('napa')::uuid limit 1;

select pg_temp.as_user('10000000-0000-4000-8000-000000000001');
set local role authenticated;
select pg_temp.put('sum', (select x::text from jsonb_array_elements(
  public.therapist_work_summary('20000000-0000-4000-8000-000000000001', null, pg_temp.v('bd')::date, pg_temp.v('bd')::date)) x
  where x ->> 'employee_id' = pg_temp.v('napa') limit 1));
reset role;

select ok(
  (pg_temp.j('sum') ->> 'tips')::numeric = 140
  and (pg_temp.j('sum') ->> 'tips_cash')::numeric = 100
  and (pg_temp.j('sum') ->> 'tips_transfer')::numeric = 40,
  'ทิปรวม 140 = เงินสด 100 + โอน 40');
select ok(
  (pg_temp.j('sum') ->> 'pay_total')::numeric = (pg_temp.j('sum') ->> 'fee_estimate')::numeric
    + (pg_temp.j('sum') ->> 'guarantee')::numeric + (pg_temp.j('sum') ->> 'adjustments')::numeric + 140,
  'ค่าแรงรวมยังเท่าเดิม (ค่ามือ + ประกัน + ปรับ + ทิปรวม)');

select * from finish();
rollback;
