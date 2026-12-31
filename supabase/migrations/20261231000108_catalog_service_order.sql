-- =============================================================================
-- 108 — แคตตาล็อกบริการ: เรียงตาม "ลำดับ" ที่เจ้าของร้านตั้งในหน้าบริการ
--   เดิม view ใช้ branch_services.sort_order ซึ่งไม่มีหน้าจอให้ตั้ง
--   ใช้กับหน้ารับลูกค้า / คิว / จอง และเว็บลูกค้า (query เรียงด้วย sort_order อยู่แล้ว)
-- =============================================================================

create or replace view public.v_public_branch_services
with (security_invoker = true)
as
select
  o.id               as option_id,
  bs.id              as branch_service_id,
  bs.company_id,
  bs.branch_id,
  s.id               as service_id,
  s.name,
  s.name_en,
  s.description,
  s.image_path,
  c.id               as category_id,
  c.name             as category_name,
  o.duration_minutes,
  p.price,
  s.sort_order,
  c.sort_order       as category_sort_order
from public.branch_services bs
join public.services s on s.id = bs.service_id and s.is_active
join public.service_categories c on c.id = s.category_id and c.is_active
join public.branch_service_options o on o.branch_service_id = bs.id and o.is_active
join public.service_price_histories p
  on p.branch_service_option_id = o.id
 and p.status = 'ACTIVE'
 and p.effective_from <= now()
 and (p.effective_to is null or p.effective_to > now())
where bs.is_active;
