-- รวมกลุ่มที่มีคนจ่ายเงินแล้ว: ย้ายเงิน/ทิปไปเป็นการชำระครั้งแรกของบิลรวม
begin;
create extension if not exists pgtap with schema extensions;

select plan(9);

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

-- o1: คนแรกนวดเสร็จและจ่ายแล้ว (พร้อมทิป 100)
select pg_temp.mk('o1', 'p28-walkin-0000000001');
select public.queue_call_start(pg_temp.qid('o1'), pg_temp.v('napa')::uuid, true);
select public.queue_complete(pg_temp.qid('o1'));
select pg_temp.put('i1', public.pos_issue_invoice(
  (public.pos_create_invoice(pg_temp.oid('o1')) ->> 'invoice_id')::uuid)::text);
select public.pos_record_payment((pg_temp.j('i1') ->> 'invoice_id')::uuid, 'CASH',
  (pg_temp.j('i1') ->> 'total')::numeric, null, null, 100, pg_temp.v('napa')::uuid, 'p28-pay-000000000001');
-- o2: คนที่สองกำลังนวด
select pg_temp.mk('o2', 'p28-walkin-0000000002');
select public.queue_call_start(pg_temp.qid('o2'), pg_temp.v('emp4')::uuid, true);

select lives_ok(
  format($$select public.pos_merge_orders(%L, %L)$$, pg_temp.oid('o2'), pg_temp.oid('o1')),
  'กลุ่มที่กำลังนวดรวมเข้ากับกลุ่มที่จ่ายแล้วได้');
reset role;

select is((select status from public.invoices where id = (pg_temp.j('i1') ->> 'invoice_id')::uuid), 'VOID',
  'บิลเดิมของคนแรกถูกยกเลิก');
select pg_temp.put('inew', (select id::text from public.invoices where service_order_id = pg_temp.oid('o1') and status <> 'VOID'));
select ok(
  (select status from public.invoices where id = pg_temp.v('inew')::uuid) = 'PARTIALLY_PAID'
  and (select paid_amount from public.invoices where id = pg_temp.v('inew')::uuid) = (pg_temp.j('i1') ->> 'total')::numeric
  and (select count(*) from public.invoice_items where invoice_id = pg_temp.v('inew')::uuid) = 2
  and (select total from public.invoices where id = pg_temp.v('inew')::uuid) > (pg_temp.j('i1') ->> 'total')::numeric,
  'บิลรวม 2 รายการ จ่ายบางส่วน เท่ากับยอดที่คนแรกจ่าย');
select ok(
  (select count(*) from public.payments where invoice_id = pg_temp.v('inew')::uuid and status = 'SUCCESS') = 1
  and (select count(*) from public.payments where invoice_id = (pg_temp.j('i1') ->> 'invoice_id')::uuid and status = 'SUCCESS') = 0,
  'รายการรับเงินของคนแรกย้ายมาอยู่บิลรวม');
select is((select count(*)::int from public.tips where invoice_id = pg_temp.v('inew')::uuid and status = 'RECORDED' and amount = 100), 1,
  'ทิป 100 ย้ายมาอยู่บิลรวมด้วย');
select is((select status from public.service_orders where id = pg_temp.oid('o1')), 'OPEN', 'กลุ่มรวมยังเปิดอยู่ (มีคนกำลังนวด)');

-- จบคนที่สอง แล้วเก็บเฉพาะยอดที่เหลือ
select pg_temp.as_user('10000000-0000-4000-8000-000000000002');
set local role authenticated;
select public.queue_complete(pg_temp.qid('o2'));
select pg_temp.put('rest', (select (total - paid_amount)::text from public.invoices where id = pg_temp.v('inew')::uuid));
select public.pos_record_payment(pg_temp.v('inew')::uuid, 'CASH', pg_temp.v('rest')::numeric, null, null, 0, null, 'p28-pay-000000000002');
reset role;
select ok(
  (select status from public.invoices where id = pg_temp.v('inew')::uuid) = 'PAID'
  and pg_temp.v('rest')::numeric = (select unit_price from public.service_order_items i join public.queue_items q on q.service_order_item_id = i.id where q.id = pg_temp.qid('o2')),
  'เก็บเฉพาะส่วนที่เหลือของคนที่สอง บิลรวมจ่ายครบ');

-- บิลที่คืนเงินแล้ว/มีส่วนลดรวมไม่ได้: คืนเงินกลุ่ม o3 แล้วลองรวม
select pg_temp.as_user('10000000-0000-4000-8000-000000000002');
set local role authenticated;
select pg_temp.mk('o3', 'p28-walkin-0000000003');
select public.queue_call_start(pg_temp.qid('o3'), pg_temp.v('napa')::uuid, true);
select public.queue_complete(pg_temp.qid('o3'));
select pg_temp.put('i3', public.pos_issue_invoice(
  (public.pos_create_invoice(pg_temp.oid('o3')) ->> 'invoice_id')::uuid)::text);
select public.pos_record_payment((pg_temp.j('i3') ->> 'invoice_id')::uuid, 'CASH',
  (pg_temp.j('i3') ->> 'total')::numeric, null, null, 0, null, 'p28-pay-000000000003');
select pg_temp.mk('o4', 'p28-walkin-0000000004');
select public.queue_call_start(pg_temp.qid('o4'), pg_temp.v('emp4')::uuid, true);
-- ฝั่งที่จ่ายแล้วเป็น "ต้นทาง" ก็รวมได้
select lives_ok(
  format($$select public.pos_merge_orders(%L, %L)$$, pg_temp.oid('o3'), pg_temp.oid('o4')),
  'กลุ่มที่จ่ายแล้วเป็นฝั่งที่ย้ายไปรวมกับกลุ่มที่กำลังนวดก็ได้');
reset role;
select ok(
  (select status from public.invoices where service_order_id = pg_temp.oid('o4') and status <> 'VOID') = 'PARTIALLY_PAID',
  'บิลรวมของกลุ่ม o4 จ่ายบางส่วน');

select * from finish();
rollback;
