-- ทิปหมอวิ่ง + เจ้าของร้านแก้รายจ่าย (migration 104)
begin;
create extension if not exists pgtap with schema extensions;

select plan(16);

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
insert into storage.objects (bucket_id, name) values
  ('expense-photos', '20000000-0000-4000-8000-000000000001/30000000-0000-4000-8000-000000000001/a.jpg');

select pg_temp.as_user('10000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.pos_open_session('30000000-0000-4000-8000-000000000001', 500, null);
select pg_temp.put('o1', public.pos_create_walkin('30000000-0000-4000-8000-000000000001', null,
  (public.pos_available_starts('30000000-0000-4000-8000-000000000001', array[pg_temp.v('thai60')::uuid]) -> 0 ->> 'starts_at')::timestamptz,
  array[pg_temp.v('thai60')::uuid], null, 'p32-walkin-0000000001')::text);
select pg_temp.put('q', pg_temp.j('o1') -> 'items' -> 0 ->> 'queue_id');
select public.queue_call_start(pg_temp.v('q')::uuid, null, true, 'หมอนอก', false);
select public.queue_complete(pg_temp.v('q')::uuid);
select pg_temp.put('i', public.pos_issue_invoice(
  (public.pos_create_invoice((pg_temp.j('o1') ->> 'order_id')::uuid) ->> 'invoice_id')::uuid)::text);

select is(public.pos_invoice_therapists((pg_temp.j('i') ->> 'invoice_id')::uuid) -> 0 ->> 'freelance_name', 'หมอนอก',
  'หมอวิ่งอยู่ในตัวเลือกให้ทิป');
select throws_ok(format($$select public.pos_record_payment_tips(%L, 'CASH', %s, null, null,
    '[{"freelance_name":"คนอื่น","amount":100}]', 'p32-pay-bad-0000001')$$, pg_temp.j('i') ->> 'invoice_id', pg_temp.j('i') ->> 'total'),
  '22023', null, 'ชื่อหมอวิ่งที่ไม่ได้ทำงานในบิลรับทิปไม่ได้');
select pg_temp.put('paid', public.pos_record_payment_tips((pg_temp.j('i') ->> 'invoice_id')::uuid, 'CASH',
  (pg_temp.j('i') ->> 'total')::numeric, null, null, '[{"freelance_name":"หมอนอก","amount":100}]', 'p32-pay-000000000001')::text);
select is(pg_temp.j('paid') -> 'tips' -> 0 ->> 'nickname', 'หมอนอก', 'บิลแสดงทิปหมอวิ่ง');
select is((public.pos_finance_board('30000000-0000-4000-8000-000000000001') -> 'unpaid_cash_tips' -> 0 ->> 'amount')::numeric,
  100::numeric, 'ทิปหมอวิ่งขึ้นในรายการรอจ่าย');

-- รายจ่าย: พนักงานบันทึกได้ แต่แก้/ยกเลิกเองไม่ได้
select pg_temp.put('e', public.pos_record_expense('20000000-0000-4000-8000-000000000001', '30000000-0000-4000-8000-000000000001',
  80, 'ค่าน้ำแข็ง', '20000000-0000-4000-8000-000000000001/30000000-0000-4000-8000-000000000001/a.jpg', false, null)::text);
select throws_ok(format($$select public.owner_update_expense(%L, 90, 'x', %L)$$, pg_temp.v('e'), pg_temp.v('bd')),
  '42501', null, 'พนักงานแก้รายจ่ายไม่ได้');
select is(public.pos_void_expense(pg_temp.v('e')::uuid, 'บันทึกผิด'), 'REQUESTED', 'พนักงานได้แค่ส่งคำขอยกเลิก');

reset role;
select pg_temp.as_user('10000000-0000-4000-8000-000000000001');
set local role authenticated;
select is((select (r ->> 'tips')::numeric from jsonb_array_elements(public.therapist_work_summary(
    '20000000-0000-4000-8000-000000000001', null, pg_temp.v('bd')::date - 1, pg_temp.v('bd')::date + 1)) r
    where r ->> 'nickname' = 'หมอนอก'), 100::numeric, 'สรุปค่าแรงหมอวิ่งรวมทิป');
select is((select count(*)::int from jsonb_array_elements(public.shop_statement('20000000-0000-4000-8000-000000000001',
    '30000000-0000-4000-8000-000000000001', pg_temp.v('bd')::date, pg_temp.v('bd')::date) -> 'rows') r
    where r ->> 'tip' = 'หมอ หมอนอก ฿100 (เงินสด)'), 1, 'Statement บอกทิปหมอวิ่ง');
select lives_ok(format($$select public.owner_update_expense(%L, 90, 'ค่าน้ำแข็ง 2 ถุง', %L)$$, pg_temp.v('e'), pg_temp.v('bd')),
  'OWNER แก้รายจ่ายได้');
reset role;
select is((select amount from public.expenses where id = pg_temp.v('e')::uuid), 90::numeric, 'ยอดใหม่ถูกบันทึก');
select is((select photo_path is not null and note = 'ค่าน้ำแข็ง 2 ถุง' from public.expenses where id = pg_temp.v('e')::uuid),
  true, 'หมายเหตุใหม่ + รูปเดิมยังอยู่');
select throws_ok(format($$update public.expenses set amount = 1 where id = %L$$, pg_temp.v('e')),
  '23514', null, 'แก้ตรง ๆ นอกฟังก์ชันไม่ได้');

select pg_temp.as_user('10000000-0000-4000-8000-000000000002');
set local role authenticated;
select lives_ok($$select public.pos_pay_out_walkin_tips('30000000-0000-4000-8000-000000000001', 'หมอนอก')$$, 'จ่ายทิปหมอวิ่ง');
reset role;
select is((select status from public.tips where freelance_name = 'หมอนอก'), 'PAID_OUT', 'ทิปหมอวิ่งเป็นจ่ายแล้ว');
select is(jsonb_array_length(public.pos_finance_board('30000000-0000-4000-8000-000000000001') -> 'unpaid_cash_tips'), 0,
  'ไม่เหลือทิปรอจ่าย');

select pg_temp.owner_step_up();
set local role authenticated;
select lives_ok($$select public.create_commission_payout('20000000-0000-4000-8000-000000000001',
  (now() at time zone 'Asia/Bangkok')::date - 1)$$, 'สร้างรอบจ่ายได้ตามปกติ');
reset role;

select * from finish();
rollback;
