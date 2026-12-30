-- Statement ร้าน: ส่งตำแหน่งรูปสลิปของรายการที่โอน
begin;
create extension if not exists pgtap with schema extensions;

select plan(2);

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
-- ค่ามือสุทธิของพนักงานวันนี้ (ค่ามือที่ยังใช้ + รายการหักคืน)
create or replace function pg_temp.pay(p_emp text) returns numeric language plpgsql as $$
begin
  perform private.sync_commissions('20000000-0000-4000-8000-000000000001');
  return (select coalesce(sum(amount), 0) from public.commissions
           where employee_id = p_emp::uuid and kind = 'SERVICE' and status <> 'VOID')
       + (select coalesce(sum(amount), 0) from public.commission_adjustments where employee_id = p_emp::uuid);
end;
$$;
create or replace function pg_temp.tip(p_emp text) returns numeric language sql security definer as $$
  select coalesce(sum(amount), 0) from public.tips where employee_id = p_emp::uuid and status = 'RECORDED'
$$;
select pg_temp.put('napa', '40000000-0000-4000-8000-000000000002');
update public.company_settings set freelance_fuel_amount = 50 where company_id = '20000000-0000-4000-8000-000000000001';

select pg_temp.as_user('10000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.pos_open_session('30000000-0000-4000-8000-000000000001', 500, null);
select pg_temp.put('o1', public.pos_create_walkin('30000000-0000-4000-8000-000000000001', null,
  (public.pos_available_starts('30000000-0000-4000-8000-000000000001', array[pg_temp.v('thai60')::uuid]) -> 0 ->> 'starts_at')::timestamptz,
  array[pg_temp.v('thai60')::uuid], null, 'p33-walkin-0000000001')::text);
select pg_temp.put('q', pg_temp.j('o1') -> 'items' -> 0 ->> 'queue_id');
reset role;
set local role authenticated;
select pg_temp.put('o1', public.pos_create_walkin('30000000-0000-4000-8000-000000000001', null,
  (public.pos_available_starts('30000000-0000-4000-8000-000000000001', array[pg_temp.v('thai60')::uuid]) -> 0 ->> 'starts_at')::timestamptz,
  array[pg_temp.v('thai60')::uuid], null, 'p33-walkin-0000000001')::text);
select pg_temp.put('q', pg_temp.j('o1') -> 'items' -> 0 ->> 'queue_id');
select public.queue_call_start(pg_temp.v('q')::uuid, pg_temp.v('napa')::uuid, true);
select public.queue_complete(pg_temp.v('q')::uuid);
select pg_temp.put('i', public.pos_issue_invoice(
  (public.pos_create_invoice((pg_temp.j('o1') ->> 'order_id')::uuid) ->> 'invoice_id')::uuid)::text);
set local role service_role;
select pg_temp.put('chk', public.record_payment_slip_check('10000000-0000-4000-8000-000000000002',
  (pg_temp.j('i') ->> 'invoice_id')::uuid,
  '20000000-0000-4000-8000-000000000001/30000000-0000-4000-8000-000000000001/a/1.jpg', (pg_temp.j('i') ->> 'total')::numeric,
  'VERIFIED', null, 'ok', jsonb_build_object('trans_ref', 'P33REF0001', 'amount', (pg_temp.j('i') ->> 'total')::numeric))::text);
reset role;
select pg_temp.as_user('10000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.pos_record_payment((pg_temp.j('i') ->> 'invoice_id')::uuid, 'BANK_TRANSFER',
  (pg_temp.j('i') ->> 'total')::numeric, (pg_temp.j('chk') ->> 'slip_check_id')::uuid, null, 0, null, 'p33-pay-000000000001');
reset role;
select pg_temp.as_user('10000000-0000-4000-8000-000000000001');
set local role authenticated;
select pg_temp.put('st', public.shop_statement('20000000-0000-4000-8000-000000000001', '30000000-0000-4000-8000-000000000001',
  pg_temp.v('bd')::date, pg_temp.v('bd')::date)::text);
reset role;
select is((select r -> 'slips' -> 0 ->> 'path' from jsonb_array_elements(pg_temp.j('st') -> 'rows') r where (r ->> 'in')::numeric > 0),
  '20000000-0000-4000-8000-000000000001/30000000-0000-4000-8000-000000000001/a/1.jpg', 'บริการที่จ่ายโอนส่งตำแหน่งสลิปมาด้วย');
select is((select count(*)::int from jsonb_array_elements(pg_temp.j('st') -> 'rows') r where jsonb_typeof(r -> 'slips') <> 'array'),
  0, 'ทุกรายการมี slips เป็น array');

select * from finish();
rollback;
