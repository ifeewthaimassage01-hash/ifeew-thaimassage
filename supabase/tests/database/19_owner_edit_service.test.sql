-- เจ้าของร้านแก้บริการของคิวที่จบแล้ว
begin;
create extension if not exists pgtap with schema extensions;

select plan(14);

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
  array[pg_temp.v('thai60')::uuid], null, 'p19-walkin-0000000001')::text);
select pg_temp.put('q', pg_temp.j('o1') -> 'items' -> 0 ->> 'queue_id');
select public.queue_call(pg_temp.v('q')::uuid, pg_temp.v('napa')::uuid, true);
select public.queue_accept(pg_temp.v('q')::uuid);
select public.queue_start(pg_temp.v('q')::uuid);
select public.queue_complete(pg_temp.v('q')::uuid);
select pg_temp.put('i', public.pos_issue_invoice(
  (public.pos_create_invoice((pg_temp.j('o1') ->> 'order_id')::uuid) ->> 'invoice_id')::uuid)::text);
select public.pos_record_payment((pg_temp.j('i') ->> 'invoice_id')::uuid, 'CASH',
  (pg_temp.j('i') ->> 'total')::numeric, null, null, 100, pg_temp.v('napa')::uuid, 'p19-pay-000000000001');

reset role;
-- เพิ่มระยะเวลา 90 นาที ราคา 500 ค่ามือ 200 (มีผลตั้งแต่อดีต)
select pg_temp.put('long', gen_random_uuid()::text);
insert into public.branch_service_options (id, company_id, branch_service_id, duration_minutes)
select pg_temp.v('long')::uuid, company_id, branch_service_id, 95 from public.branch_service_options where id = pg_temp.v('thai60')::uuid;
insert into public.service_price_histories (company_id, branch_service_option_id, price, therapist_fee, effective_from, reason)
values ('20000000-0000-4000-8000-000000000001', pg_temp.v('long')::uuid, 500, 200, '2026-01-01', 'ทดสอบ');
create or replace function pg_temp.inv() returns public.invoices language sql security definer as $$
  select * from public.invoices where service_order_id = (pg_temp.j('o1') ->> 'order_id')::uuid and status <> 'VOID'
$$;
select pg_temp.put('old_total', (pg_temp.inv()).total::text);
select pg_temp.put('old_no', (pg_temp.inv()).invoice_number);
select is(pg_temp.pay(pg_temp.v('napa')), 120::numeric, 'ก่อนแก้: ค่ามือ 120');

set local role authenticated;
select throws_ok(format('select public.owner_edit_queue_service(%L, %L, true, ''แก้'' || ''บริการ'')', pg_temp.v('q'), pg_temp.v('long')),
  '42501', null, 'พนักงานแก้บริการไม่ได้');
reset role;
select pg_temp.owner_step_up();
set local role authenticated;
select is((select (x ->> 'paid_change')::numeric from jsonb_array_elements(
             public.owner_queue_service_options(pg_temp.v('q')::uuid) -> 'options') x where x ->> 'option_id' = pg_temp.v('long')),
  500 - pg_temp.v('old_total')::numeric, 'บอกยอดที่ต้องเก็บเพิ่ม');
select throws_ok(format('select public.owner_edit_queue_service(%L, %L, false, ''ลงบริการผิด'')', pg_temp.v('q'), pg_temp.v('long')),
  '22023', null, 'ยอดเปลี่ยนต้องยืนยันเรื่องเงิน');
select public.owner_edit_queue_service(pg_temp.v('q')::uuid, pg_temp.v('long')::uuid, true, 'ลงบริการผิด');
reset role;
select is((pg_temp.inv()).total, 500::numeric, 'บิลใหม่ยอด 500');
select is((pg_temp.inv()).status, 'PAID', 'บิลใหม่จ่ายครบ');
select is((pg_temp.inv()).invoice_number <> pg_temp.v('old_no'), true, 'บิลใหม่ได้เลขใหม่');
select is((select string_agg(method || ':' || status || ':' || trim_scale(amount), ',' order by status) from public.payments
            where invoice_id in (select id from public.invoices where service_order_id = (pg_temp.j('o1') ->> 'order_id')::uuid)),
  'CASH:SUCCESS:500,CASH:VOID:' || trim_scale(pg_temp.v('old_total')::numeric), 'ยอดรับเป็น 500 รายการเดิม Void');
select is(pg_temp.pay(pg_temp.v('napa')), 200::numeric, 'ค่ามือเป็น 200');
select is((select invoice_id from public.tips where status = 'RECORDED' and employee_id = pg_temp.v('napa')::uuid),
  (pg_temp.inv()).id, 'ทิปย้ายตามไปบิลใหม่');

-- จ่ายค่ามือแล้ว แก้กลับเป็น 60 นาที = หักคืน 200 ได้ 120
with p as (insert into public.commission_payouts (company_id, period_to)
           values ('20000000-0000-4000-8000-000000000001', pg_temp.v('bd')::date) returning id)
update public.commissions c set status = 'PAID', payout_id = p.id from p
 where c.employee_id = pg_temp.v('napa')::uuid and c.status = 'ACCRUED' and c.kind = 'SERVICE';
set local role authenticated;
select public.owner_edit_queue_service(pg_temp.v('q')::uuid, pg_temp.v('thai60')::uuid, true, 'แก้กลับ');
reset role;
select is((pg_temp.inv()).total, pg_temp.v('old_total')::numeric, 'ยอดบิลกลับเท่าเดิม');
select is(pg_temp.pay(pg_temp.v('napa')), 120::numeric, 'ค่ามือสุทธิ 120 หลังหักคืน');
select is((select count(*) from public.service_edit_logs where kind = 'SERVICE'), 2::bigint, 'มีประวัติ 2 รายการ');
select throws_ok(format('update public.service_order_items set unit_price = 1 where service_order_id = %L', pg_temp.j('o1') ->> 'order_id'),
  '23514', null, 'นอกฟังก์ชันยังแก้ Snapshot ไม่ได้');

select * from finish();
rollback;
