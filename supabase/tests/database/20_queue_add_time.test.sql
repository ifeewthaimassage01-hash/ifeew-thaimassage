-- ต่อเวลาในรายการเดิม
begin;
create extension if not exists pgtap with schema extensions;

select plan(9);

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
  array[pg_temp.v('thai60')::uuid], null, 'p20-walkin-0000000001')::text);
select pg_temp.put('q', pg_temp.j('o1') -> 'items' -> 0 ->> 'queue_id');
select public.queue_call(pg_temp.v('q')::uuid, pg_temp.v('napa')::uuid, true);
select public.queue_accept(pg_temp.v('q')::uuid);
select public.queue_start(pg_temp.v('q')::uuid);
reset role;
select pg_temp.put('long', gen_random_uuid()::text);
insert into public.branch_service_options (id, company_id, branch_service_id, duration_minutes)
select pg_temp.v('long')::uuid, company_id, branch_service_id, 95 from public.branch_service_options where id = pg_temp.v('thai60')::uuid;
insert into public.service_price_histories (company_id, branch_service_option_id, price, therapist_fee, effective_from, reason)
values ('20000000-0000-4000-8000-000000000001', pg_temp.v('long')::uuid, 500, 200, '2026-01-01', 'ทดสอบ');
create or replace function pg_temp.item() returns public.service_order_items language sql security definer as $$
  select i.* from public.service_order_items i join public.queue_items q on q.service_order_item_id = i.id
   where q.id = pg_temp.v('q')::uuid
$$;
create or replace function pg_temp.ends() returns timestamptz language sql security definer as $$
  select planned_ends_at from public.queue_items where id = pg_temp.v('q')::uuid
$$;
select pg_temp.put('ends', pg_temp.ends()::text);
set local role authenticated;
-- เปิดหน้าชำระเงินไว้แล้ว (บิลยังไม่รับเงิน)
select pg_temp.put('i', public.pos_issue_invoice(
  (public.pos_create_invoice((pg_temp.j('o1') ->> 'order_id')::uuid) ->> 'invoice_id')::uuid)::text);
select is((select count(*) from jsonb_array_elements(public.queue_add_time_options(pg_temp.v('q')::uuid)) x
            where x ->> 'option_id' = pg_temp.v('long')), 1::bigint, 'มีตัวเลือกเวลาที่นานกว่า');
select public.queue_add_time(pg_temp.v('q')::uuid, pg_temp.v('long')::uuid);
select throws_ok(format('select public.queue_add_time(%L, %L)', pg_temp.v('q'), pg_temp.v('long')),
  '22023', null, 'กดซ้ำไม่บวกเวลาซ้ำ');
reset role;
select is((pg_temp.item()).duration_minutes, 95, 'รายการเดิมเป็น 95 นาที');
select is((pg_temp.item()).unit_price, 500::numeric, 'ราคาตามระยะเวลาใหม่');
select is(pg_temp.ends(), pg_temp.v('ends')::timestamptz + interval '35 minutes', 'เวลาจบเลื่อนออก');
select is((select count(*) from public.queue_items q join public.service_order_items i on i.id = q.service_order_item_id
            where i.service_order_id = (pg_temp.j('o1') ->> 'order_id')::uuid), 1::bigint, 'ไม่มีรายการใหม่');
select is((select status from public.invoices where id = (pg_temp.j('i') ->> 'invoice_id')::uuid), 'VOID', 'บิลที่ยังไม่รับเงินถูกยกเลิก');
set local role authenticated;
select public.queue_complete(pg_temp.v('q')::uuid);
select pg_temp.put('i2', public.pos_issue_invoice(
  (public.pos_create_invoice((pg_temp.j('o1') ->> 'order_id')::uuid) ->> 'invoice_id')::uuid)::text);
select is((pg_temp.j('i2') ->> 'total')::numeric, 500::numeric, 'บิลใหม่ใช้ราคาใหม่');
select throws_ok(format('select public.queue_add_time(%L, %L)', pg_temp.v('q'), pg_temp.v('long')),
  '23514', null, 'จบแล้วต่อเวลาไม่ได้');
reset role;

select * from finish();
rollback;
