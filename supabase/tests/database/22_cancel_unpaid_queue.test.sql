-- ยกเลิกคิวที่กำลังนวด / รอชำระเงิน
begin;
create extension if not exists pgtap with schema extensions;

select plan(11);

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
  array[pg_temp.v('thai60')::uuid], null, 'p22-walkin-0000000001')::text);
select pg_temp.put('q', pg_temp.j('o1') -> 'items' -> 0 ->> 'queue_id');
reset role;
create or replace function pg_temp.queue() returns public.queue_items language sql security definer as $$
  select * from public.queue_items where id = pg_temp.v('q')::uuid
$$;
set local role authenticated;
select public.queue_call_start(pg_temp.v('q')::uuid, pg_temp.v('napa')::uuid, true);
select public.queue_complete(pg_temp.v('q')::uuid);
select pg_temp.put('i', public.pos_issue_invoice(
  (public.pos_create_invoice((pg_temp.j('o1') ->> 'order_id')::uuid) ->> 'invoice_id')::uuid)::text);
select throws_ok(format('select public.queue_cancel(%L, %L)', pg_temp.v('q'), ''),
  '22023', null, 'ต้องมีเหตุผล');
select lives_ok(format('select public.queue_cancel(%L, %L)', pg_temp.v('q'), 'ลูกค้าไม่จ่าย'), 'ยกเลิกคิวรอชำระเงินได้');
reset role;
select is((pg_temp.queue()).status, 'CANCELLED', 'คิวเป็นยกเลิก');
select is((select status from public.invoices where id = (pg_temp.j('i') ->> 'invoice_id')::uuid), 'VOID', 'บิลที่ค้างถูกยกเลิก');
select is((select status from public.service_orders where id = (pg_temp.j('o1') ->> 'order_id')::uuid), 'CANCELLED', 'Order ถูกยกเลิก');
select is(pg_temp.pay(pg_temp.v('napa')), 0::numeric, 'ไม่มีค่ามือ');

-- บิลที่รับเงินแล้วยกเลิกไม่ได้
set local role authenticated;
select pg_temp.put('o2', public.pos_create_walkin('30000000-0000-4000-8000-000000000001', null,
  (public.pos_available_starts('30000000-0000-4000-8000-000000000001', array[pg_temp.v('thai60')::uuid]) -> 0 ->> 'starts_at')::timestamptz,
  array[pg_temp.v('thai60')::uuid], null, 'p22-walkin-0000000002')::text);
select pg_temp.put('q', pg_temp.j('o2') -> 'items' -> 0 ->> 'queue_id');
select public.queue_call_start(pg_temp.v('q')::uuid, pg_temp.v('napa')::uuid, true);
select public.queue_complete(pg_temp.v('q')::uuid);
select pg_temp.put('i', public.pos_issue_invoice(
  (public.pos_create_invoice((pg_temp.j('o2') ->> 'order_id')::uuid) ->> 'invoice_id')::uuid)::text);
select public.pos_record_payment((pg_temp.j('i') ->> 'invoice_id')::uuid, 'CASH',
  (pg_temp.j('i') ->> 'total')::numeric, null, null, 100, pg_temp.v('napa')::uuid, 'p22-pay-000000000001');
select throws_ok(format('select public.queue_cancel(%L, %L)', pg_temp.v('q'), 'ลองยกเลิก'),
  '23514', null, 'รับเงินแล้วยกเลิกไม่ได้');
reset role;
select is((pg_temp.queue()).status, 'COMPLETED', 'คิวที่จ่ายแล้วไม่เปลี่ยน');

-- ยกเลิกระหว่างนวด
set local role authenticated;
select pg_temp.put('o3', public.pos_create_walkin('30000000-0000-4000-8000-000000000001', null,
  (public.pos_available_starts('30000000-0000-4000-8000-000000000001', array[pg_temp.v('thai60')::uuid]) -> 0 ->> 'starts_at')::timestamptz,
  array[pg_temp.v('thai60')::uuid], null, 'p22-walkin-0000000003')::text);
select pg_temp.put('q', pg_temp.j('o3') -> 'items' -> 0 ->> 'queue_id');
select public.queue_call_start(pg_temp.v('q')::uuid, pg_temp.v('napa')::uuid, true);
select lives_ok(format('select public.queue_cancel(%L, %L)', pg_temp.v('q'), 'ยกเลิกคิว'), 'ยกเลิกคิวที่กำลังนวดได้');
reset role;
select is((pg_temp.queue()).status, 'CANCELLED', 'คิวเป็นยกเลิก (ระหว่างนวด)');
select is((select count(*)::int from public.service_assignments where queue_item_id = pg_temp.v('q')::uuid and status <> 'CANCELLED'),
  0, 'หมอว่าง ไม่ติดคิวนี้');

select * from finish();
rollback;
