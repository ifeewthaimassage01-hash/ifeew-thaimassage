-- =============================================================================
-- 102 — ค่าแรงหมอในกลุ่ม LINE: ส่งเฉพาะหมอประจำ (ไม่มีหมอวิ่ง)
-- =============================================================================

create or replace function private.line_pay_data(p_company_id uuid, p_branch_id uuid, p_date date)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_out jsonb;
begin
  perform private.sync_commissions(p_company_id);

  with work as (
    select a.employee_id, count(distinct a.queue_item_id) as services
      from public.service_assignments a
      join public.queue_items q on q.id = a.queue_item_id
     where a.company_id = p_company_id and a.employee_id is not null
       and (p_branch_id is null or a.branch_id = p_branch_id)
       and a.status = 'COMPLETED' and q.status = 'COMPLETED' and q.queue_date = p_date
     group by a.employee_id
  ),
  cm as (
    select c.employee_id,
           sum(c.amount) filter (where c.kind = 'SERVICE') as fee,
           sum(c.amount) filter (where c.kind = 'GUARANTEE') as guarantee
      from public.commissions c
     where c.company_id = p_company_id and c.status <> 'VOID'
       and (p_branch_id is null or c.branch_id = p_branch_id) and c.business_date = p_date
     group by c.employee_id
  ),
  adj as (
    select j.employee_id, sum(j.amount) as amount
      from public.commission_adjustments j
     where j.company_id = p_company_id
       and (p_branch_id is null or j.branch_id = p_branch_id) and j.business_date = p_date
     group by j.employee_id
  ),
  tp as (
    select t.employee_id, sum(t.amount) as tips
      from public.tips t
     where t.company_id = p_company_id
       and (p_branch_id is null or t.branch_id = p_branch_id) and t.status <> 'VOID'
       and (t.created_at at time zone 'Asia/Bangkok')::date = p_date
     group by t.employee_id
  ),
  ids as (
    select employee_id from work union select employee_id from cm
    union select employee_id from adj union select employee_id from tp
  ),
  people as (
    select e.nickname as name, coalesce(w.services, 0) as services,
           coalesce(cm.fee, 0) as fee, coalesce(cm.guarantee, 0) as guarantee,
           coalesce(adj.amount, 0) as adjustments, coalesce(tp.tips, 0) as tips, 0::numeric as fuel
      from ids
      join public.employees e on e.id = ids.employee_id
      left join work w on w.employee_id = ids.employee_id
      left join cm on cm.employee_id = ids.employee_id
      left join adj on adj.employee_id = ids.employee_id
      left join tp on tp.employee_id = ids.employee_id
  ),
  shown as (
    select p.*, p.fee + p.guarantee + p.adjustments + p.tips + p.fuel as total
      from people p
     where p.services > 0 or p.fee + p.guarantee + p.adjustments + p.tips + p.fuel <> 0
  )
  select jsonb_build_object(
           'regular', coalesce(jsonb_agg(to_jsonb(s) order by s.total desc, s.name), '[]'::jsonb),
           'total', coalesce(sum(s.total), 0),
           'people', count(*))
    into v_out
    from shown s;

  return v_out || jsonb_build_object('date', p_date, 'date_label', to_char(p_date, 'DD/MM/YYYY'));
end;
$$;

create or replace function private.line_pay_text(p jsonb, p_title text)
returns text
language sql
immutable
set search_path = ''
as $$
  select concat_ws(E'\n',
    '💆 ' || p_title || coalesce(' · ' || (p->>'branch_name'), ''),
    (select string_agg((x->>'name') || ' ' || private.line_baht((x->>'total')::numeric) || ' (' || (x->>'services') || ' งาน)', E'\n')
       from jsonb_array_elements(p->'regular') x),
    'รวมจ่ายหมอ ' || private.line_baht((p->>'total')::numeric));
$$;
