-- ย้อนจบบริการโดยเจ้าของร้าน (ตลอดวัน ถ้ายังไม่รับเงิน) + รวมกลุ่มที่นวดเสร็จ/บิลยังไม่จ่าย + รวมหลายกลุ่ม
begin;
create extension if not exists pgtap with schema extensions;

select plan(8);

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
create or replace function pg_temp.v(p_key text) returns text language sql as $$ select v from t where k = p_key $$;
create or replace function pg_temp.j(p_key text) returns jsonb language sql as $$ select v::jsonb from t where k = p_key $$;
create or replace function pg_temp.put(p_key text, p_val text) returns text language sql as $$
  insert into t values (p_key, p_val) on conflict (k) do update set v = excluded.v returning v
$$;
create or replace function pg_temp.as_user(p_sub text) returns void language sql as $$
  select set_config('request.jwt.claims',
    json_build_object('sub', p_sub, 'role', 'authenticated', 'aal', 'aal1')::text, true)::text;
  select null::void;
$$;
create or replace function pg_temp.owner_step_up() returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object(
    'sub', '10000000-0000-4000-8000-000000000001', 'role', 'authenticated', 'aal', 'aal2',
    'amr', json_build_array(json_build_object('method', 'totp', 'timestamp', extract(epoch from now())::bigint))
  )::text, true)::text;
  select null::void;
$$;
create or replace function pg_temp.mk(p_key text, p_idem text) returns text language sql as $$
  select pg_temp.put(p_key, public.pos_create_walkin('30000000-0000-4000-8000-000000000001', null,
    (public.pos_available_starts('30000000-0000-4000-8000-000000000001', array[pg_temp.v('thai60')::uuid]) -> 0 ->> 'starts_at')::timestamptz,
    array[pg_temp.v('thai60')::uuid], null, p_idem)::text)
$$;
create or replace function pg_temp.qid(p_key text) returns uuid language sql as $$
  select (pg_temp.j(p_key) -> 'items' -> 0 ->> 'queue_id')::uuid
$$;
create or replace function pg_temp.oid(p_key text) returns uuid language sql as $$
  select (pg_temp.j(p_key) ->> 'order_id')::uuid
$$;
select pg_temp.put('napa', '40000000-0000-4000-8000-000000000002');
select pg_temp.put('emp4', '40000000-0000-4000-8000-000000000004');

select pg_temp.as_user('10000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.pos_open_session('30000000-0000-4000-8000-000000000001', 500, null);

-- O2: นวดเสร็จและรับเงินแล้ว
select pg_temp.mk('o2', 'p27-walkin-0000000002');
select public.queue_call_start(pg_temp.qid('o2'), pg_temp.v('napa')::uuid, true);
select public.queue_complete(pg_temp.qid('o2'));
select pg_temp.put('i2', public.pos_issue_invoice(
  (public.pos_create_invoice(pg_temp.oid('o2')) ->> 'invoice_id')::uuid)::text);
select public.pos_record_payment((pg_temp.j('i2') ->> 'invoice_id')::uuid, 'CASH',
  (pg_temp.j('i2') ->> 'total')::numeric, null, null, 0, null, 'p27-pay-000000000002');

-- O3: นวดเสร็จ ออกบิลแล้วแต่ยังไม่จ่าย
select pg_temp.mk('o3', 'p27-walkin-0000000003');
select public.queue_call_start(pg_temp.qid('o3'), pg_temp.v('napa')::uuid, true);
select public.queue_complete(pg_temp.qid('o3'));
select pg_temp.put('i3', public.pos_issue_invoice(
  (public.pos_create_invoice(pg_temp.oid('o3')) ->> 'invoice_id')::uuid)::text);
reset role;
update public.queue_items set completed_at = now() - interval '30 minutes'
 where id in (pg_temp.qid('o2'), pg_temp.qid('o3'));

-- เจ้าของร้าน: ย้อนบิลที่จ่ายแล้วไม่ได้ · ย้อนบิลที่ยังไม่จ่ายได้แม้เกิน 15 นาที
select pg_temp.owner_step_up();
set local role authenticated;
select throws_ok(
  format($$select public.queue_undo_complete(%L, 'ย้อนคิว')$$, pg_temp.qid('o2')),
  '23514', 'บิลนี้รับเงินแล้ว ย้อนไม่ได้ (ให้เจ้าของร้านยกเลิกบิลก่อน)', 'บิลที่รับเงินแล้วย้อนจบไม่ได้');
select lives_ok(
  format($$select public.queue_undo_complete(%L, 'ย้อนคิว')$$, pg_temp.qid('o3')),
  'เจ้าของร้านย้อนจบได้แม้เกิน 15 นาที (บิลยังไม่จ่าย)');
reset role;
select is((select status from public.queue_items where id = pg_temp.qid('o3')), 'IN_SERVICE',
  'คิวที่ย้อนกลับเป็นกำลังนวด');

-- พนักงานย้อนเกิน 15 นาทีไม่ได้ (ย้อนจบคิว o3 ใหม่ทีหลัง: ตั้งเวลาจบย้อนหลังแล้วให้พนักงานลอง)
select pg_temp.as_user('10000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.queue_complete(pg_temp.qid('o3'));
reset role;
update public.queue_items set completed_at = now() - interval '30 minutes' where id = pg_temp.qid('o3');
set local role authenticated;
select throws_ok(
  format($$select public.queue_undo_complete(%L, 'ย้อนคิว')$$, pg_temp.qid('o3')),
  '23514', 'ย้อนการจบบริการได้ภายใน 15 นาทีเท่านั้น (เจ้าของร้านย้อนได้ตลอดวัน)', 'พนักงานย้อนเกิน 15 นาทีไม่ได้');

-- O4 กำลังนวด รวมเข้ากับ O3 (นวดเสร็จ บิลยังไม่จ่าย)
select pg_temp.mk('o4', 'p27-walkin-0000000004');
select public.queue_call_start(pg_temp.qid('o4'), pg_temp.v('emp4')::uuid, true);
select lives_ok(
  format($$select public.pos_merge_orders(%L, %L)$$, pg_temp.oid('o4'), pg_temp.oid('o3')),
  'กลุ่มที่กำลังนวดรวมเข้ากับกลุ่มที่นวดเสร็จ (บิลยังไม่จ่าย) ได้');
reset role;
select ok(
  (select status from public.invoices where id = (pg_temp.j('i3') ->> 'invoice_id')::uuid) = 'VOID'
  and (select status from public.service_orders where id = pg_temp.oid('o3')) = 'OPEN',
  'บิลที่ยังไม่จ่ายถูกยกเลิก · กลุ่มปลายทางกลับเป็น OPEN เพราะมีงานค้าง');

-- รวมกลุ่มที่รับเงินแล้วไม่ได้
select pg_temp.as_user('10000000-0000-4000-8000-000000000002');
set local role authenticated;
select throws_ok(
  format($$select public.pos_merge_orders(%L, %L)$$, pg_temp.oid('o3'), pg_temp.oid('o2')),
  '23514', 'กลุ่มนี้รับเงินแล้ว รวมไม่ได้ (ให้ยกเลิกบิลก่อน)', 'กลุ่มที่รับเงินแล้วรวมไม่ได้');

-- รวมหลายกลุ่มในครั้งเดียว
select pg_temp.mk('o5', 'p27-walkin-0000000005');
select pg_temp.mk('o6', 'p27-walkin-0000000006');
select pg_temp.put('many', public.pos_merge_orders_many(
  array[pg_temp.oid('o3'), pg_temp.oid('o5'), pg_temp.oid('o6')])::text);
reset role;
select ok(
  jsonb_array_length(pg_temp.j('many') -> 'items') = 4
  and (select count(*) from public.service_orders where id in (pg_temp.oid('o3'), pg_temp.oid('o5'), pg_temp.oid('o6')) and status = 'OPEN') = 1,
  'รวม 3 กลุ่มเป็นกลุ่มเดียว (4 คิว) ในครั้งเดียว');

select * from finish();
rollback;
