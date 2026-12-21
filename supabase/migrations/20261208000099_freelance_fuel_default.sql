-- =============================================================================
-- ค่าน้ำมันหมอวิ่ง: เจ้าของร้านเลือกได้ว่าให้ติ๊ก “มีค่าน้ำมัน” ไว้ล่วงหน้าหรือไม่ (ค่าเริ่มต้น = ติ๊ก)
-- (จำนวนเงินยังใช้ company_settings.freelance_fuel_amount เดิม)
-- =============================================================================
alter table public.company_settings
  add column if not exists freelance_fuel_default boolean not null default true;
comment on column public.company_settings.freelance_fuel_default is 'ติ๊ก "มีค่าน้ำมัน" ไว้ล่วงหน้าเมื่อเลือกหมอวิ่ง';
grant update (freelance_fuel_default) on public.company_settings to authenticated;
