-- =============================================================================
-- 106 — รายจ่ายของเจ้าของร้าน แยกจากของพนักงาน และพนักงานมองไม่เห็น
--   by_owner = เจ้าของร้านเป็นผู้บันทึก (ยกเว้นค่าน้ำมันหมอวิ่งที่ระบบบันทึกเอง — เป็นงานหน้าร้าน)
--   พนักงานมองไม่เห็นทั้งรายการ รูปหลักฐาน และขอยกเลิกไม่ได้
-- =============================================================================

alter table public.expenses add column if not exists by_owner boolean not null default false;

-- รายการเดิม: ปิด trigger ชั่วคราว (งวดที่ล็อกแล้ว/audit ไม่เกี่ยวกับการติดป้ายย้อนหลัง)
alter table public.expenses disable trigger user;
update public.expenses e set by_owner = true
 where e.category <> 'FREELANCE_FUEL'
   and exists (select 1 from public.company_memberships cm
                where cm.company_id = e.company_id and cm.user_id = e.recorded_by and cm.role = 'OWNER');
alter table public.expenses enable trigger user;

create or replace function private.tg_expenses_by_owner()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.by_owner := new.category <> 'FREELANCE_FUEL' and private.is_company_owner(new.company_id);
  return new;
end;
$$;
drop trigger if exists expenses_by_owner on public.expenses;
create trigger expenses_by_owner before insert on public.expenses
  for each row execute function private.tg_expenses_by_owner();

drop policy if exists expenses_select on public.expenses;
create policy expenses_select on public.expenses
  for select to authenticated
  using (private.is_company_owner(company_id)
         or (not by_owner and branch_id is not null and private.has_branch_access(branch_id)));

-- รูปหลักฐาน: รูปของรายจ่ายเจ้าของร้านเปิดได้เฉพาะเจ้าของร้าน
create or replace function private.can_access_expense_folder(p_name text)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select case
    when split_part(p_name, '/', 2) = 'hq' then private.is_company_owner(private.try_uuid(split_part(p_name, '/', 1)))
    else exists (
      select 1 from public.branches b
       where b.id = private.try_uuid(split_part(p_name, '/', 2))
         and b.company_id = private.try_uuid(split_part(p_name, '/', 1))
         and private.has_branch_access(b.id)
         and (private.is_company_owner(b.company_id)
              or not exists (select 1 from public.expenses x where x.photo_path = p_name and x.by_owner)))
  end;
$$;

create or replace function public.expenses_list(p_company_id uuid, p_branch_id uuid, p_from date, p_to date)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if p_branch_id is null then
    if not private.is_company_owner(p_company_id) then
      raise exception 'ไม่มีสิทธิ์' using errcode = 'insufficient_privilege';
    end if;
  else
    perform private.require_branch_access(p_branch_id);
  end if;
  if p_from is null or p_to is null or p_to < p_from or p_to - p_from > 92 then
    raise exception 'ช่วงวันที่ต้องไม่เกิน 92 วัน' using errcode = 'invalid_parameter_value';
  end if;
  return coalesce((
    select jsonb_agg(jsonb_build_object(
      'expense_id', e.id, 'amount', e.amount, 'note', e.note, 'photo_path', e.photo_path, 'occurred_on', e.occurred_on,
      'payment_source', e.payment_source, 'is_large', e.is_large, 'status', e.status, 'category', e.category,
      'recorded_by_name', pr.display_name, 'created_at', e.created_at,
      'session_open', s.status = 'OPEN',
      'void_requested_at', e.void_requested_at, 'void_request_reason', e.void_request_reason,
      'void_reason', e.void_reason, 'by_owner', e.by_owner) order by e.created_at desc)
      from public.expenses e
      left join public.profiles pr on pr.id = e.recorded_by
      left join public.pos_sessions s on s.id = e.pos_session_id
     where e.company_id = p_company_id
       and (case when p_branch_id is null then e.branch_id is null else e.branch_id = p_branch_id end)
       and e.occurred_on between p_from and p_to
       and (not e.by_owner or private.is_company_owner(e.company_id))
  ), '[]'::jsonb);
end;
$$;

create or replace function public.pos_void_expense(p_expense_id uuid, p_reason text)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  e        public.expenses;
  v_owner  boolean;
  v_open   boolean;
begin
  select * into e from public.expenses where id = p_expense_id for update;
  if e.id is null then
    raise exception 'ไม่พบรายจ่าย' using errcode = 'no_data_found';
  end if;
  v_owner := private.is_company_owner(e.company_id);
  if e.by_owner and not v_owner then
    raise exception 'ไม่พบรายจ่าย' using errcode = 'no_data_found';
  end if;
  if not v_owner and (e.branch_id is null or not private.has_branch_access(e.branch_id)) then
    raise exception 'ไม่มีสิทธิ์' using errcode = 'insufficient_privilege';
  end if;
  if e.status = 'VOID' then
    raise exception 'รายจ่ายนี้ยกเลิกแล้ว' using errcode = 'check_violation';
  end if;
  if p_reason is null or char_length(trim(p_reason)) < 3 then
    raise exception 'กรุณาระบุเหตุผล' using errcode = 'invalid_parameter_value';
  end if;
  v_open := e.pos_session_id is not null
            and (select status from public.pos_sessions where id = e.pos_session_id) = 'OPEN';

  if not v_owner then
    update public.expenses
       set void_requested_at = now(), void_requested_by = auth.uid(), void_request_reason = left(trim(p_reason), 500)
     where id = e.id;
    return 'REQUESTED';
  end if;

  perform set_config('app.audit_reason', trim(p_reason), true);
  if v_open then
    insert into public.pos_cash_movements (company_id, branch_id, pos_session_id, movement_type, category, amount, reason, expense_id)
    values (e.company_id, e.branch_id, e.pos_session_id, 'CASH_IN', 'EXPENSE_REVERSAL', e.amount,
            'ยกเลิกรายจ่าย: ' || left(trim(p_reason), 400), e.id);
  end if;
  update public.expenses
     set status = 'VOID', voided_at = now(), voided_by = auth.uid(), void_reason = left(trim(p_reason), 500)
   where id = e.id;
  return 'VOIDED';
end;
$$;
