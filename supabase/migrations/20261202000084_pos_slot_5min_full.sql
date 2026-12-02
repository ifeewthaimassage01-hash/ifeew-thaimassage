-- =============================================================================
-- 084 — เวลาเริ่ม walk-in หน้าร้าน: ทุก 5 นาที + แสดงช่วงที่เต็มพร้อมเหตุผล
--   เดิม (083): คืนเฉพาะช่วงที่ว่าง ทุก 10 นาที
--   ใหม่: คืน "ทุกช่วง" ของวัน (ทุก 5 นาที) พร้อม
--     full      = true เมื่อทรัพยากรไม่พอ
--     resources = [{ name, used, capacity, need }] ของทรัพยากรที่ไม่พอ (เช่น เตียง 5/5)
--   ฝั่งหน้าจอใช้ full เพื่อติดป้าย "เต็ม" และไม่ให้กดไปต่อ — การจองจริงยังถูกตรวจซ้ำโดย trigger เหมือนเดิม
-- =============================================================================

-- ทรัพยากรที่ไม่พอสำหรับความต้องการชุดนี้ (คืน [] ถ้าพอ)
create or replace function private.capacity_shortfall(p_branch_id uuid, p_demands jsonb)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  r        record;
  v_cap    integer;
  v_used   integer;
  v_need   integer;
  v_name   text;
  v_result jsonb := '[]'::jsonb;
begin
  for r in
    select (d ->> 'resource_type_id')::uuid as type_id
      from jsonb_array_elements(coalesce(p_demands, '[]'::jsonb)) d
     group by 1
     order by 1
  loop
    select case when status = 'ACTIVE' then total_quantity else 0 end into v_cap
      from public.branch_resources
     where branch_id = p_branch_id and resource_type_id = r.type_id;
    v_cap := coalesce(v_cap, 0);

    select coalesce(sum((d ->> 'quantity')::int), 0) into v_need
      from jsonb_array_elements(p_demands) d
     where (d ->> 'resource_type_id')::uuid = r.type_id;

    -- ยอดที่ถูกใช้อยู่สูงสุดในช่วงที่ต้องการ (ไม่รวมความต้องการใหม่)
    with win as (
      select min((d ->> 'starts_at')::timestamptz) as ws, max((d ->> 'ends_at')::timestamptz) as we
        from jsonb_array_elements(p_demands) d
       where (d ->> 'resource_type_id')::uuid = r.type_id
    ),
    existing as (
      select a.starts_at as s, a.ends_at as e, a.quantity as q
        from public.resource_allocations a, win
       where a.branch_id = p_branch_id and a.resource_type_id = r.type_id
         and a.starts_at < win.we and a.ends_at > win.ws
         and private.allocation_is_active(a.status, a.expires_at)
    ),
    points as (select distinct greatest(e1.s, win.ws) as t from existing e1, win)
    select coalesce(max(load), 0) into v_used
      from (
        select p.t, sum(x.q) as load
          from points p join existing x on x.s <= p.t and p.t < x.e
         group by p.t
      ) l;

    if v_used + v_need > v_cap then
      select name into v_name from public.resource_types where id = r.type_id;
      v_result := v_result || jsonb_build_object(
        'name', coalesce(v_name, 'ทรัพยากร'),
        'used', least(v_used, v_cap),
        'capacity', v_cap,
        'need', v_need);
    end if;
  end loop;
  return v_result;
end;
$$;

revoke all on function private.capacity_shortfall(uuid, jsonb) from public;

create or replace function public.pos_available_starts(p_branch_id uuid, p_option_ids uuid[])
returns jsonb
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  w          record;
  v_tz       text;
  v_buffer   integer;
  v_step     constant integer := 5;
  v_max_dur  integer;
  v_t        timestamptz;
  v_demands  jsonb;
  v_opt      uuid;
  v_short    jsonb;
  v_result   jsonb := '[]'::jsonb;
begin
  perform private.require_branch_access(p_branch_id);
  perform private.assert_branch_options(p_branch_id, p_option_ids);
  select * into w from private.branch_window_at(p_branch_id, now());
  if w.opens_at is null then
    return v_result;
  end if;
  select s.timezone, s.booking_buffer_minutes
    into v_tz, v_buffer
    from public.branches b join public.company_settings s on s.company_id = b.company_id where b.id = p_branch_id;
  select max(duration_minutes) into v_max_dur from public.branch_service_options where id = any (p_option_ids);

  v_t := to_timestamp(ceil(extract(epoch from greatest(w.opens_at, now())) / (v_step * 60)) * (v_step * 60));
  while v_t + make_interval(mins => v_max_dur) <= w.closes_at and jsonb_array_length(v_result) < 400 loop
    v_demands := '[]'::jsonb;
    foreach v_opt in array p_option_ids loop
      v_demands := v_demands || private.option_demands(v_opt, v_t, v_buffer);
    end loop;
    if private.has_capacity(p_branch_id, v_demands, false) then
      v_result := v_result || jsonb_build_object(
        'starts_at', v_t, 'time', to_char(v_t at time zone v_tz, 'HH24:MI'),
        'full', false, 'resources', '[]'::jsonb);
    else
      v_short := private.capacity_shortfall(p_branch_id, v_demands);
      v_result := v_result || jsonb_build_object(
        'starts_at', v_t, 'time', to_char(v_t at time zone v_tz, 'HH24:MI'),
        'full', true, 'resources', v_short);
    end if;
    v_t := v_t + make_interval(mins => v_step);
  end loop;
  return v_result;
end;
$$;
