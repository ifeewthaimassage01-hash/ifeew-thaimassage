// งานที่ทำเสร็จของช่วงวันที่ (กระดานคิวทีละวันทีละสาขา) — ใช้ในรายงานการเงินและหน้าต่างรายละเอียดหมอ
import { addDays, type Database, type PosBoard } from '@ifeew/shared'

export type DoneJob = {
  id: string; date: string; at: string | null; startedAt: string | null; branch: string; queue: number
  service: string; therapist: string; employeeId: string | null; orderId: string
  price: number; fuel: number; tipCash: number; tipTransfer: number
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
        id: i.item_id, date: d, at: i.completed_at, startedAt: i.started_at, branch: b.name, queue: i.queue_number,
        service: i.service_name, therapist: i.therapist?.nickname ?? '—', employeeId: i.therapist?.employee_id ?? null,
        orderId: o.order_id, price: Number(i.unit_price), fuel: Number(i.therapist?.fuel_amount ?? 0), tipCash: 0, tipTransfer: 0,
      })))
  })))
  return lists.flat().sort((a, b) => (b.at ?? b.date).localeCompare(a.at ?? a.date))
}
