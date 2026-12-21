-- ค่าแรงหมอเข้ากลุ่ม LINE: เฉพาะหมอประจำ · เข้าคิวตามกลุ่ม · push_claim คืนกลุ่มและการ์ด
begin;
create extension if not exists pgtap with schema extensions;

select plan(7);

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
  array[pg_temp.v('thai60')::uuid], null, 'p23-walkin-0000000001')::text);
select pg_temp.put('q', pg_temp.j('o1') -> 'items' -> 0 ->> 'queue_id');
reset role;
set local role authenticated;
select public.queue_call_start(pg_temp.v('q')::uuid, null, false, 'หมอวิ่งทดสอบ', false);
select public.queue_complete(pg_temp.v('q')::uuid);
reset role;
select pg_temp.put('fee', (select i.therapist_fee::text from public.service_order_items i
  where i.id = (select service_order_item_id from public.queue_items where id = pg_temp.v('q')::uuid)));
insert into private.line_groups (group_id, company_id, branch_id, group_name)
  values ('C' || repeat('a', 32), '20000000-0000-4000-8000-000000000001', null, 'ทดสอบ');
select pg_temp.put('s', private.line_pay_data('20000000-0000-4000-8000-000000000001', null, pg_temp.v('bd')::date)::text);
select is(pg_temp.j('s')::text like '%หมอวิ่งทดสอบ%', false, 'ไม่มีหมอวิ่งในข้อมูล');
select is((pg_temp.j('s') ->> 'total')::numeric,
  (select coalesce(sum((x ->> 'total')::numeric), 0) from jsonb_array_elements(pg_temp.j('s') -> 'regular') x), 'รวม = ผลรวมหมอประจำ');
select is(private.line_pay_text(pg_temp.j('s'), 'ค่าแรงหมอ') like '%หมอวิ่ง%', false, 'ข้อความสำรองไม่มีหมอวิ่ง');
-- วันที่มีแต่หมอวิ่ง = ไม่มีอะไรให้ส่ง · ใส่รายการปรับให้หมอประจำเพื่อทดสอบการส่ง
select is(private.line_pay_enqueue('20000000-0000-4000-8000-000000000001', pg_temp.v('bd')::date), 0, 'มีแต่หมอวิ่ง = ไม่ส่ง');
insert into public.commission_adjustments (company_id, branch_id, employee_id, business_date, amount, source, reason)
  values ('20000000-0000-4000-8000-000000000001', '30000000-0000-4000-8000-000000000001', pg_temp.v('napa')::uuid, pg_temp.v('bd')::date, 100, 'MANUAL', 'ทดสอบ');
select pg_temp.as_user('10000000-0000-4000-8000-000000000001');
set local role authenticated;
select is((public.line_pay_get('20000000-0000-4000-8000-000000000001') ->> 'enabled')::boolean, false, 'ค่าเริ่มต้นปิด');
reset role;
select is(private.line_pay_enqueue('20000000-0000-4000-8000-000000000001', pg_temp.v('bd')::date), 1, 'เข้าคิวหนึ่งการ์ดต่อขอบเขตกลุ่ม');
select pg_temp.put('claim', public.push_claim((select id from private.push_outbox where event = 'THERAPIST_PAY'))::text);
select is(pg_temp.j('claim') -> 'line_flex' ->> 'kind', 'therapist_pay', 'push_claim คืนการ์ดค่าแรง');
select * from finish();
rollback;
