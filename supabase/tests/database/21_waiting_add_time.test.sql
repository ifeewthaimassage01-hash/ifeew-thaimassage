-- ต่อเวลา/เพิ่มบริการของคิวที่รอเรียก
begin;
create extension if not exists pgtap with schema extensions;

select plan(10);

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
  array[pg_temp.v('thai60')::uuid], null, 'p21-walkin-0000000001')::text);
select pg_temp.put('q', pg_temp.j('o1') -> 'items' -> 0 ->> 'queue_id');
reset role;
select pg_temp.put('long', gen_random_uuid()::text);
insert into public.branch_service_options (id, company_id, branch_service_id, duration_minutes)
select pg_temp.v('long')::uuid, company_id, branch_service_id, 95 from public.branch_service_options where id = pg_temp.v('thai60')::uuid;
insert into public.service_price_histories (company_id, branch_service_option_id, price, therapist_fee, effective_from, reason)
values ('20000000-0000-4000-8000-000000000001', pg_temp.v('long')::uuid, 500, 200, '2026-01-01', 'ทดสอบ');
create or replace function pg_temp.queue(p_follow boolean) returns public.queue_items language sql security definer as $$
  select * from public.queue_items
   where case when p_follow then follows_queue_id = pg_temp.v('q')::uuid else id = pg_temp.v('q')::uuid end
$$;
create or replace function pg_temp.alloc(p_follow boolean) returns public.resource_allocations language sql security definer as $$
  select * from public.resource_allocations
   where service_order_item_id = (pg_temp.queue(p_follow)).service_order_item_id and status <> 'RELEASED' limit 1
$$;
set local role authenticated;
select public.queue_extend(pg_temp.v('q')::uuid, pg_temp.v('thai60')::uuid, 'p21-extend-00000000001');
reset role;
select is((pg_temp.queue(true)).status, 'WAITING', 'คิวรอเรียกเพิ่มบริการได้');
select is((pg_temp.queue(true)).planned_starts_at >= (pg_temp.queue(false)).planned_ends_at, true, 'รายการใหม่ต่อท้ายรายการเดิม');
select pg_temp.put('f_start', (pg_temp.queue(true)).planned_starts_at::text);
set local role authenticated;
select public.queue_add_time(pg_temp.v('q')::uuid, pg_temp.v('long')::uuid);
reset role;
select is((select duration_minutes from public.service_order_items where id = (pg_temp.queue(false)).service_order_item_id),
  95, 'คิวรอเรียกต่อเวลาได้');
select is((pg_temp.queue(true)).planned_starts_at, pg_temp.v('f_start')::timestamptz + interval '35 minutes', 'รายการต่อท้ายเลื่อนตาม');
select is((pg_temp.queue(false)).status, 'WAITING', 'ยังรอเรียกอยู่');
set local role authenticated;
select public.queue_add_time(pg_temp.v('q')::uuid, pg_temp.v('thai60')::uuid);
reset role;
select is((select duration_minutes from public.service_order_items where id = (pg_temp.queue(false)).service_order_item_id),
  60, 'ลดเวลาได้');
select is((pg_temp.queue(true)).planned_starts_at, pg_temp.v('f_start')::timestamptz, 'ลดเวลา: รายการต่อท้ายเลื่อนกลับ');
set local role authenticated;
select public.queue_add_time(pg_temp.v('q')::uuid, pg_temp.v('long')::uuid);
reset role;
set local role authenticated;
select public.queue_call_start(pg_temp.v('q')::uuid, pg_temp.v('napa')::uuid, true);
reset role;
select is((pg_temp.alloc(true)).starts_at, (pg_temp.alloc(false)).ends_at, 'เริ่มนวดแล้ว ช่วงจองไม่ซ้อนกัน');
select is((pg_temp.alloc(true)).starts_at, now() + interval '95 minutes', 'รายการต่อเริ่มหลังรายการเดิมจบ');
set local role authenticated;
select public.queue_complete(pg_temp.v('q')::uuid);
reset role;
select is((pg_temp.queue(true)).status, 'IN_SERVICE', 'จบแล้วรายการต่อเริ่มเองด้วยหมอคนเดิม');

select * from finish();
rollback;
