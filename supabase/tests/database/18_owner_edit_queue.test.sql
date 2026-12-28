-- เจ้าของร้านแก้หมอ/วิธีรับเงินของคิวที่จบแล้ว
begin;
create extension if not exists pgtap with schema extensions;

select plan(22);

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
  array[pg_temp.v('thai60')::uuid], null, 'p18-walkin-0000000001')::text);
select pg_temp.put('q', pg_temp.j('o1') -> 'items' -> 0 ->> 'queue_id');
select public.queue_call(pg_temp.v('q')::uuid, pg_temp.v('napa')::uuid, true);
select public.queue_accept(pg_temp.v('q')::uuid);
select public.queue_start(pg_temp.v('q')::uuid);
select public.queue_complete(pg_temp.v('q')::uuid);
select pg_temp.put('i', public.pos_issue_invoice(
  (public.pos_create_invoice((pg_temp.j('o1') ->> 'order_id')::uuid) ->> 'invoice_id')::uuid)::text);
select public.pos_record_payment((pg_temp.j('i') ->> 'invoice_id')::uuid, 'CASH',
  (pg_temp.j('i') ->> 'total')::numeric, null, null, 100, pg_temp.v('napa')::uuid, 'p18-pay-000000000001');

select throws_ok(format('select public.owner_queue_edit_context(%L)', pg_temp.v('q')), '42501', null, 'พนักงานดูข้อมูลแก้ไขไม่ได้');
select throws_ok(format('select public.owner_edit_queue_therapist(%L, null, ''x'', false, false, ''ทดสอบ'')', pg_temp.v('q')),
  '42501', null, 'พนักงานแก้หมอไม่ได้');
reset role;
select pg_temp.owner_step_up();
select pg_temp.put('other', (
  select x ->> 'employee_id' from jsonb_array_elements(public.owner_queue_edit_context(pg_temp.v('q')::uuid) -> 'therapists') x
   where x ->> 'employee_id' <> pg_temp.v('napa') limit 1));
select is(pg_temp.pay(pg_temp.v('napa')), 120::numeric, 'ก่อนแก้: นภาได้ค่ามือ 120');

-- 1) เปลี่ยนเป็นหมอประจำอีกคน
set local role authenticated;
select throws_ok(format('select public.owner_edit_queue_therapist(%L, %L, null, false, false, '''')', pg_temp.v('q'), pg_temp.v('other')),
  '22023', null, 'ต้องระบุเหตุผล');
select public.owner_edit_queue_therapist(pg_temp.v('q')::uuid, pg_temp.v('other')::uuid, null, false, false, 'ลงชื่อหมอผิด');
reset role;
select is(pg_temp.pay(pg_temp.v('napa')), 0::numeric, 'คนเดิมไม่ได้ค่ามือแล้ว');
select is(pg_temp.pay(pg_temp.v('other')), 120::numeric, 'คนใหม่ได้ค่ามือ 120');
select is(pg_temp.tip(pg_temp.v('other')), 100::numeric, 'ทิปย้ายไปคนใหม่');
select is(pg_temp.tip(pg_temp.v('napa')), 0::numeric, 'คนเดิมไม่มีทิปค้าง');

-- 2) เปลี่ยนเป็นหมอวิ่ง + ค่าน้ำมัน
set local role authenticated;
select public.owner_edit_queue_therapist(pg_temp.v('q')::uuid, null, 'หมอนอก', true, false, 'จริง ๆ เป็นหมอวิ่ง');
reset role;
select is(pg_temp.pay(pg_temp.v('other')), 0::numeric, 'เป็นหมอวิ่งแล้ว: หมอประจำไม่ได้ค่ามือ');
select is((select coalesce(sum(amount), 0) from public.tips where freelance_name = 'หมอนอก' and status = 'RECORDED'),
  100::numeric, 'ทิปย้ายตามไปหมอวิ่ง');
select is((select coalesce(sum(amount), 0) from public.expenses where category = 'FREELANCE_FUEL' and status = 'RECORDED'),
  50::numeric, 'บันทึกค่าน้ำมัน 50');

-- 3) กลับเป็นนภา: ค่าน้ำมันถูกยกเลิก · จ่ายค่ามือแล้วเปลี่ยนอีกครั้ง = หักคืน
set local role authenticated;
select public.owner_edit_queue_therapist(pg_temp.v('q')::uuid, pg_temp.v('napa')::uuid, null, false, false, 'กลับเป็นนภา');
reset role;
select is((select count(*) from public.expenses where category = 'FREELANCE_FUEL' and status = 'RECORDED'), 0::bigint,
  'ค่าน้ำมันถูกยกเลิก');
select is(pg_temp.pay(pg_temp.v('napa')), 120::numeric, 'นภาได้ค่ามือกลับมา');
with p as (insert into public.commission_payouts (company_id, period_to)
           values ('20000000-0000-4000-8000-000000000001', pg_temp.v('bd')::date) returning id)
update public.commissions c set status = 'PAID', payout_id = p.id from p
 where c.employee_id = pg_temp.v('napa')::uuid and c.status = 'ACCRUED' and c.kind = 'SERVICE';
set local role authenticated;
select public.owner_edit_queue_therapist(pg_temp.v('q')::uuid, pg_temp.v('other')::uuid, null, false, false, 'เปลี่ยนหลังจ่าย');
reset role;
select is(pg_temp.pay(pg_temp.v('napa')), 0::numeric, 'จ่ายแล้วถูกเปลี่ยน: มีรายการหักคืน สุทธิ 0');
select is(pg_temp.pay(pg_temp.v('other')), 120::numeric, 'คนใหม่ได้ค่ามือ');

-- 4) วิธีรับเงิน
select pg_temp.put('p1', (select id::text from public.payments where invoice_id = (pg_temp.j('i') ->> 'invoice_id')::uuid and status = 'SUCCESS'));
set local role authenticated;
select throws_ok(format('select public.owner_edit_payment_method(%L, ''BANK_TRANSFER'', null, ''ลูกค้าโอน'')', pg_temp.v('p1')),
  '22023', null, 'เงินสด → โอน ต้องแนบสลิป');
select lives_ok(format('select public.pos_invoice_slip_context(%L)', pg_temp.j('i') ->> 'invoice_id'),
  'เจ้าของแนบสลิปให้บิลที่จ่ายแล้วได้');
reset role;
select pg_temp.put('slip', public.record_payment_slip_check('10000000-0000-4000-8000-000000000001',
  (pg_temp.j('i') ->> 'invoice_id')::uuid,
  '20000000-0000-4000-8000-000000000001/30000000-0000-4000-8000-000000000001/s.jpg',
  (pg_temp.j('i') ->> 'total')::numeric, 'REVIEW', null, null, '{}'::jsonb) ->> 'slip_check_id');
set local role authenticated;
select public.owner_edit_payment_method(pg_temp.v('p1')::uuid, 'BANK_TRANSFER', pg_temp.v('slip')::uuid, 'ลูกค้าโอน');
reset role;
select is((select string_agg(method || ':' || status, ',' order by status) from public.payments
            where invoice_id = (pg_temp.j('i') ->> 'invoice_id')::uuid),
  'BANK_TRANSFER:SUCCESS,CASH:VOID', 'รายการเดิม Void รายการใหม่เป็นโอน');
select is((select count(distinct (pos_session_id, received_at)) from public.payments
            where invoice_id = (pg_temp.j('i') ->> 'invoice_id')::uuid), 1::bigint, 'รายรับอยู่กะและเวลาเดิม');
select is((select status from public.invoices where id = (pg_temp.j('i') ->> 'invoice_id')::uuid), 'PAID', 'บิลยังจ่ายครบ');
set local role authenticated;
select public.owner_edit_payment_method(
  (select (x ->> 'payment_id')::uuid from jsonb_array_elements(public.owner_queue_edit_context(pg_temp.v('q')::uuid) -> 'payments') x),
  'CASH', null, 'จริง ๆ เป็นเงินสด');
select is(jsonb_array_length(public.owner_queue_edit_context(pg_temp.v('q')::uuid) -> 'history'), 6, 'มีประวัติครบ 6 รายการ');
reset role;

-- 5) งวดที่ล็อก
insert into public.financial_periods (company_id, period_start, status, locked_at)
values ('20000000-0000-4000-8000-000000000001', date_trunc('month', pg_temp.v('bd')::date)::date, 'LOCKED', now());
set local role authenticated;
select throws_ok(format('select public.owner_edit_queue_therapist(%L, %L, null, false, false, ''หลังล็อก'')', pg_temp.v('q'), pg_temp.v('napa')),
  '23514', null, 'งวดที่ล็อกแก้ไม่ได้');
reset role;

select * from finish();
rollback;
