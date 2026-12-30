-- =============================================================================
-- 107 — เจ้าของร้านเลือกตอนบันทึกได้ว่าเป็นรายจ่ายของพนักงาน (พนักงานเห็น) หรือของเจ้าของร้าน
--   ค่าเริ่มต้นยังเป็นของเจ้าของร้าน (pos_record_expense เดิม)
-- =============================================================================

create or replace function private.tg_expenses_by_owner()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.by_owner := new.category <> 'FREELANCE_FUEL'
    and private.is_company_owner(new.company_id)
    and coalesce(current_setting('app.expense_for_staff', true), '') <> 'on';
  return new;
end;
$$;

create or replace function public.owner_record_staff_expense(
  p_company_id  uuid,
  p_branch_id   uuid,
  p_amount      numeric,
  p_note        text,
  p_photo_path  text,
  p_occurred_on date
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid;
begin
  if not private.is_company_owner(p_company_id) then
    raise exception 'เฉพาะเจ้าของร้านเท่านั้น' using errcode = 'insufficient_privilege';
  end if;
  if p_branch_id is null then
    raise exception 'รายจ่ายของพนักงานต้องระบุสาขา' using errcode = 'invalid_parameter_value';
  end if;
  perform set_config('app.expense_for_staff', 'on', true);
  v_id := public.pos_record_expense(p_company_id, p_branch_id, p_amount, p_note, p_photo_path, false, p_occurred_on);
  perform set_config('app.expense_for_staff', '', true);
  return v_id;
end;
$$;
revoke all on function public.owner_record_staff_expense(uuid, uuid, numeric, text, text, date) from public, anon;
grant execute on function public.owner_record_staff_expense(uuid, uuid, numeric, text, text, date) to authenticated;
