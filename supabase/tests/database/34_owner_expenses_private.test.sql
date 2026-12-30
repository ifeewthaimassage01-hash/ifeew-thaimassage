-- รายจ่ายเจ้าของร้าน พนักงานมองไม่เห็น (migration 106)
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
  ('expense-photos', '20000000-0000-4000-8000-000000000001/30000000-0000-4000-8000-000000000001/staff.jpg'), ('expense-photos', '20000000-0000-4000-8000-000000000001/30000000-0000-4000-8000-000000000001/owner.jpg'),
  ('expense-photos', '20000000-0000-4000-8000-000000000001/30000000-0000-4000-8000-000000000001/for-staff.jpg');

select pg_temp.as_user('10000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.pos_record_expense('20000000-0000-4000-8000-000000000001', '30000000-0000-4000-8000-000000000001', 50, 'ของพนักงาน', '20000000-0000-4000-8000-000000000001/30000000-0000-4000-8000-000000000001/staff.jpg', false, pg_temp.v('bd')::date);
reset role;
select pg_temp.as_user('10000000-0000-4000-8000-000000000001');
set local role authenticated;
select public.pos_record_expense('20000000-0000-4000-8000-000000000001', '30000000-0000-4000-8000-000000000001', 50, 'ของเจ้าของ', '20000000-0000-4000-8000-000000000001/30000000-0000-4000-8000-000000000001/owner.jpg', false, pg_temp.v('bd')::date);
select is((select count(*)::int from jsonb_array_elements(public.expenses_list('20000000-0000-4000-8000-000000000001', '30000000-0000-4000-8000-000000000001', pg_temp.v('bd')::date, pg_temp.v('bd')::date))), 2, 'เจ้าของร้านเห็นทั้งสองรายการ');
reset role;
select pg_temp.put('own', (select id::text from public.expenses where note = 'ของเจ้าของ'));

select pg_temp.as_user('10000000-0000-4000-8000-000000000002');
set local role authenticated;
select is((select count(*)::int from jsonb_array_elements(public.expenses_list('20000000-0000-4000-8000-000000000001', '30000000-0000-4000-8000-000000000001', pg_temp.v('bd')::date, pg_temp.v('bd')::date))), 1, 'พนักงานเห็นเฉพาะของพนักงาน');
select is((select count(*)::int from public.expenses where note = 'ของเจ้าของ'), 0, 'อ่านตารางตรง ๆ ก็ไม่เห็น');
select is((select count(*)::int from storage.objects where name like '%/owner.jpg'), 0, 'เปิดรูปของเจ้าของร้านไม่ได้');
select is((select count(*)::int from storage.objects where name like '%/staff.jpg'), 1, 'เปิดรูปของพนักงานได้');
select throws_ok(format($$select public.pos_void_expense(%L, 'ลองยกเลิก')$$, pg_temp.v('own')), 'P0002', null, 'พนักงานขอยกเลิกของเจ้าของร้านไม่ได้');
reset role;

select pg_temp.as_user('10000000-0000-4000-8000-000000000001');
set local role authenticated;
select public.owner_record_staff_expense('20000000-0000-4000-8000-000000000001', '30000000-0000-4000-8000-000000000001', 50,
  'ลงให้พนักงาน', '20000000-0000-4000-8000-000000000001/30000000-0000-4000-8000-000000000001/for-staff.jpg', pg_temp.v('bd')::date);
reset role;
select is((select by_owner from public.expenses where note = 'ลงให้พนักงาน'), false, 'เจ้าของร้านบันทึกเป็นของพนักงานได้');
select pg_temp.as_user('10000000-0000-4000-8000-000000000002');
set local role authenticated;
select is((select count(*)::int from public.expenses where note = 'ลงให้พนักงาน'), 1, 'พนักงานเห็นรายการนั้น');
reset role;

select * from finish();
rollback;
