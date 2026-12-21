// งานที่ทำเสร็จของช่วงวันที่ (กระดานคิวทีละวันทีละสาขา) — ใช้ในรายงานการเงินและหน้าต่างรายละเอียดหมอ
import { addDays, paymentMethodLabels, type Database, type PaymentMethod, type PosBoard } from '@ifeew/shared'

export type DoneJob = {
  id: string; queueId: string; date: string; at: string | null; startedAt: string | null; branch: string; queue: number
  service: string; therapist: string; employeeId: string | null; orderId: string
  price: number; fuel: number; tipCash: number; tipTransfer: number
  method: string // วิธีที่ลูกค้าจ่ายบิลของงานนี้ · ว่าง = ยังไม่จ่าย
}

export async function fetchDoneJobs(
  supabase: ReturnType<typeof useSupabaseClient<Database>>,
  branches: Array<{ branch_id: string; name: string }>,
  from: string,
  to: string,
): Promise<DoneJob[]> {
  const days: string[] = []
  for (let d = from; d <= to; d = addDays(d, 1)) days.push(d)
  const lists = await Promise.all(branches.flatMap((b) => days.map(async (d) => {
    const board = (await must(supabase.rpc('pos_board', { p_branch_id: b.branch_id, p_date: d }))) as unknown as PosBoard
    return board.orders.flatMap((o) => o.items
      .filter((i) => i.queue_status === 'COMPLETED' && i.item_status === 'ACTIVE')
      .map((i): DoneJob => ({
        id: i.item_id, queueId: i.queue_id, date: d, at: i.completed_at, startedAt: i.started_at, branch: b.name, queue: i.queue_number,
        service: i.service_name, therapist: i.therapist?.nickname ?? '—', employeeId: i.therapist?.employee_id ?? null,
        orderId: o.order_id, price: Number(i.unit_price), fuel: Number(i.therapist?.fuel_amount ?? 0), tipCash: 0, tipTransfer: 0, method: '',
      })))
  })))
  const jobs = lists.flat().sort((a, b) => (b.at ?? b.date).localeCompare(a.at ?? a.date))
  await addMethods(supabase, jobs)
  return jobs
}

// แบบเดียวกับ therapist_pay_daily: เฉพาะบิลที่จ่ายครบแล้ว · แบ่งจ่ายหลายแบบ = "เงินสด + โอน"
async function addMethods(supabase: ReturnType<typeof useSupabaseClient<Database>>, jobs: DoneJob[]) {
  if (!jobs.length) return
  const items = await must(supabase.from('invoice_items').select('invoice_id, service_order_item_id')
    .in('service_order_item_id', jobs.map((j) => j.id)))
  const ids = [...new Set((items ?? []).map((i) => i.invoice_id))]
  if (!ids.length) return
  const [invoices, payments] = await Promise.all([
    must(supabase.from('invoices').select('id').in('id', ids).eq('status', 'PAID')),
    must(supabase.from('payments').select('invoice_id, method').in('invoice_id', ids).eq('status', 'SUCCESS')),
  ])
  const paid = new Set((invoices ?? []).map((v) => v.id))
  for (const job of jobs) {
    const bills = (items ?? []).filter((i) => i.service_order_item_id === job.id && paid.has(i.invoice_id)).map((i) => i.invoice_id)
    const labels = (payments ?? []).filter((p) => bills.includes(p.invoice_id!)).map((p) => paymentMethodLabels[p.method as PaymentMethod])
    job.method = [...new Set(labels)].sort().join(' + ')
  }
}
