import type { Database } from '@ifeew/shared'

/**
 * รูปสลิปทุกใบของแต่ละการรับเงิน: payment_id → [path, ...]
 * รูปใบแรกมาจาก invoice_view อยู่แล้ว · รูปเพิ่มอ่านจาก payment_slip_checks (RLS = สิทธิ์สาขา)
 * อ่านรูปเพิ่มไม่สำเร็จ (เช่น ยังไม่รัน migration 109) = แสดงรูปแรกตามเดิม
 */
export async function fetchPaymentSlips(
  supabase: ReturnType<typeof useSupabaseClient<Database>>,
  payments: Array<{ payment_id: string; slip_path?: string | null }>,
): Promise<Record<string, string[]>> {
  const withSlip = payments.filter((p) => p.slip_path)
  if (!withSlip.length) return {}
  const { data } = await supabase.from('payments')
    .select('id, payment_slip_checks(extra_slip_paths)')
    .in('id', withSlip.map((p) => p.payment_id))
  const rows = (data ?? []) as unknown as Array<{ id: string; payment_slip_checks: { extra_slip_paths: string[] } | null }>
  const extras = new Map(rows.map((r) => [r.id, r.payment_slip_checks?.extra_slip_paths ?? []]))
  return Object.fromEntries(withSlip.map((p) => [p.payment_id, [p.slip_path!, ...(extras.get(p.payment_id) ?? [])]]))
}
