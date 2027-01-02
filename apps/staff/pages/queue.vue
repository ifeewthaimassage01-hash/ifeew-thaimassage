<script setup lang="ts">
// คิววันนี้ของสาขา (Realtime): เรียกคิว/เลือกหมอ, หมอรับคิว, เริ่ม-จบบริการ, ยกเลิก
// มือถือ: แท็บ รอเรียก / กำลังให้บริการ / เสร็จ-ยกเลิก · จอใหญ่แสดงครบทุกคอลัมน์
// Phase 6: เปลี่ยนหมอระหว่างบริการ, เปลี่ยนเวลา, เพิ่มบริการ, ย้อนเริ่ม/จบ (15 นาที), หมอกดคิวด้วย PIN โดยไม่ต้อง logout หน้าร้าน
import { Banknote, CircleCheck, Clock, EllipsisVertical, GripVertical, HandHeart, History, Hourglass, KeyRound, Pencil, Users } from '@lucide/vue'
import {
  QUEUE_OVERDUE_MINUTES,
  QUEUE_UNDO_MINUTES,
  bangkokTime,
  formatBaht,
  newIdempotencyKey,
  formatDuration,
  formatQueueNumber,
  type PosBoard,
  type PosOrder,
  type PosOrderItem,
  type PosTherapist,
  type QueueStatus,
  type Database,
  type FinanceBoard,
  addDays,
  bangkokToday,
  type InvoiceView,
  paymentMethodLabels,
  type PaymentMethod
} from '@ifeew/shared'


const { confirm } = useDialog()
type CatalogRow = Database['public']['Views']['v_public_branch_services']['Row']

type Row = PosOrderItem & { order: PosOrder }

const supabase = useSupabaseClient()
const { activeBranch, company, isOwner } = useAccess()
const { board, loading, error, load } = usePosBoard()

// มือถือ: 2 แท็บ — "คิวตอนนี้" (รอเรียก + กำลังให้บริการ) / "เสร็จ / ยกเลิก" · จอใหญ่แสดงครบ 3 คอลัมน์
const mobileTab = ref<'active' | 'done'>('active')
const isDesktop = useMediaQuery('(min-width: 1024px)')
// กล่องที่แสดง: จอใหญ่ = 3 คอลัมน์ · มือถือ "คิวตอนนี้" = กล่องเดียว (รอเรียก + กำลังให้บริการ มีป้ายสถานะบนการ์ด)
const panels = computed(() => {
  if (isDesktop.value) return columns
  if (mobileTab.value === 'done') return [columns[2]!]
  return [{ key: 'active' as const, title: 'คิวตอนนี้' }]
})
// รวมบิล: ย้ายคิวทั้งออเดอร์ไปอยู่กับออเดอร์อื่นของวันนี้ (pos_merge_orders — migration 049)
const activeItems = (o: PosOrder) => o.items.filter((i) => i.queue_status !== 'CANCELLED')
function groupLabel(o: PosOrder) {
  const nums = activeItems(o).map((i) => i.queue_number).sort((a, b) => a - b)
  if (!nums.length) return 'กลุ่มนี้'
  return nums.length === 1
    ? `คิว ${formatQueueNumber(nums[0]!)}`
    : `คิว ${formatQueueNumber(nums[0]!)}–${formatQueueNumber(nums[nums.length - 1]!)} (${nums.length} คน)`
}
// ปลายทาง: กลุ่มของวันนี้ที่ยังเปิดอยู่ หรือนวดเสร็จแล้ว (จ่ายแล้วก็ได้ — เงินที่จ่ายแล้วย้ายไปเป็นการชำระครั้งแรกของบิลรวม)
//   ถ้าคิวที่กดนวดเสร็จแล้ว ต้องรวมกับกลุ่มที่ยังมีคนนวดอยู่ (รวมกลุ่มที่เสร็จหมดแล้วเข้าด้วยกันไม่มีประโยชน์)
const mergeTargets = (r: Row) =>
  (board.value?.orders ?? []).filter(
    (o) => o.order_id !== r.order.order_id && activeItems(o).length
      && (r.queue_status === 'COMPLETED' ? o.status === 'OPEN' : o.status === 'OPEN' || o.status === 'COMPLETED'),
  )
// ย้ายได้: ออเดอร์ของวันนี้ที่ยังเปิด ไม่ได้มาจากการจอง และมีกลุ่มอื่นให้ไปรวม
// ฝั่งที่กดได้: คิวที่ยังไม่เสร็จ หรือคิวที่นวดเสร็จแล้ว (จ่ายแล้วหรือยัง) เพื่อไปรวมกับกลุ่มที่กำลังนวด
const canMerge = (r: Row) =>
  !r.order.booking_id && !isCarried(r) && r.order.status !== 'CANCELLED' && mergeTargets(r).length > 0
  && (r.queue_status === 'COMPLETED' || r.order.status === 'OPEN')
const mergeDialog = ref(false)
const mergeRow = ref<Row | null>(null)
const mergePicked = ref<string[]>([]) // เลือกได้หลายกลุ่ม แล้วรวมกับกลุ่มของคิวนี้ในครั้งเดียว
function openMerge(r: Row) {
  mergeRow.value = r
  mergePicked.value = []
  mergeDialog.value = true
}
function toggleMerge(orderId: string) {
  mergePicked.value = mergePicked.value.includes(orderId)
    ? mergePicked.value.filter((x) => x !== orderId)
    : [...mergePicked.value, orderId]
}
async function merge(r: Row) {
  if (!mergePicked.value.length) return
  busy.value = r.queue_id
  try {
    await must(supabase.rpc('pos_merge_orders_many', { p_order_ids: [r.order.order_id, ...mergePicked.value] }))
    mergeDialog.value = false
    ok(`รวม ${mergePicked.value.length + 1} กลุ่มเป็นบิลเดียวแล้ว`)
    await load()
  } catch (e) {
    fail(e)
  } finally {
    busy.value = null
  }
}

// ลากคิวไปวางบนคิวของอีกกลุ่ม = เปิดหน้าต่างรวมบิลโดยเลือกปลายทางไว้ให้ (การรวมย้อนกลับไม่ได้ จึงต้องกดยืนยัน)
const rowById = (id: string) => panels.value.flatMap((c) => byColumn(c.key)).find((r) => r.queue_id === id)
// คู่ที่รวมได้ [ฝั่งที่ย้าย, ฝั่งปลายทาง] — ลากทิศไหนก็ได้ (เช่น ลากคิวจากการจองไปหาคิวหน้าร้าน)
function mergePair(sourceId: string, targetId: string): [Row, Row] | null {
  const a = rowById(sourceId)
  const b = rowById(targetId)
  if (!a || !b) return null
  const fits = (x: Row, y: Row) => canMerge(x) && mergeTargets(x).some((o) => o.order_id === y.order.order_id)
  return fits(a, b) ? [a, b] : fits(b, a) ? [b, a] : null
}
const { dragId, overId, point: dragPoint, start: startDrag, hold: holdDrag } = useDragDrop({
  canDrop: (source, target) => !!mergePair(source, target),
  onDrop: (source, target) => {
    const pair = mergePair(source, target)
    if (!pair) return
    openMerge(pair[0])
    mergePicked.value = [pair[1].order.order_id]
  },
})
const dragRow = computed(() => (dragId.value ? rowById(dragId.value) : undefined))

// จัดกลุ่มคิวในกล่องตามออเดอร์ (มาด้วยกัน) โดยคงลำดับเลขคิว — กลุ่มอยู่ตำแหน่งของคิวแรกในกลุ่ม
function groupsOf(key: ColumnKey) {
  const groups: Array<{ orderId: string; rows: Row[] }> = []
  for (const r of byColumn(key)) {
    const g = groups.find((x) => x.orderId === r.order.order_id)
    if (g) g.rows.push(r)
    else groups.push({ orderId: r.order.order_id, rows: [r] })
  }
  return groups
}
// สี/ไอคอนของแต่ละคอลัมน์ (โทนเดียวกับพื้นครีม — ใช้สีเฉพาะจุดและป้ายจำนวน)
function columnTone(key: string) {
  if (key === 'waiting') return { dot: 'bg-brand-accent', pill: 'bg-pending-soft text-pending-ink', icon: Hourglass, empty: 'ไม่มีคิวรอเรียก' }
  if (key === 'service') return { dot: 'bg-success', pill: 'bg-success-soft text-success-ink', icon: HandHeart, empty: 'ยังไม่มีใครกำลังนวดหรือรอชำระ' }
  if (key === 'done') return { dot: 'bg-muted-soft', pill: 'bg-secondary text-heading', icon: CircleCheck, empty: 'ยังไม่มีคิวที่เสร็จ' }
  return { dot: 'bg-primary', pill: 'bg-secondary text-heading', icon: Hourglass, empty: 'ไม่มีคิวตอนนี้' }
}
const isWaiting = (s: QueueStatus) => ['WAITING', 'CALLED', 'ACCEPTED'].includes(s)
const message = ref<{ type: 'success' | 'error' | 'info'; text: string } | null>(null)
const busy = ref<string | null>(null)
const ok = (text: string) => (message.value = { type: 'success', text })
const fail = (e: unknown) => (message.value = { type: 'error', text: errorText(e) })

const now = ref(Date.now())
useLiveInterval(() => (now.value = Date.now()), 30_000)

// คิวค้างจากวันก่อน: กระดาน (pos_board) มีเฉพาะวันนี้ แต่คิวที่ไม่ได้กดจบ/ยกเลิกยังทำให้หมอ "ติดคิว"
//   ดึงออเดอร์ของวันเหล่านั้นมาแสดงด้วย จะได้กดจบหรือยกเลิกได้
const OPEN_QUEUE: QueueStatus[] = ['WAITING', 'CALLED', 'ACCEPTED', 'IN_SERVICE']
const carried = ref<PosOrder[]>([])
const carriedError = ref<string | null>(null)
async function loadCarried() {
  const branchId = activeBranch.value?.branch_id
  const today = board.value?.business_date
  if (!branchId || !today) {
    carried.value = []
    return
  }
  try {
    const stale = await must(
      supabase.from('queue_items').select('queue_date').eq('branch_id', branchId).in('status', OPEN_QUEUE).lt('queue_date', today),
    )
    const dates = [...new Set((stale ?? []).map((s) => s.queue_date))].sort()
    const boards = await Promise.all(dates.map((d) => must(supabase.rpc('pos_board', { p_branch_id: branchId, p_date: d }))))
    if (activeBranch.value?.branch_id !== branchId) return
    carried.value = boards.flatMap((b) =>
      (b as unknown as PosBoard).orders.filter((o) => o.items.some((i) => OPEN_QUEUE.includes(i.queue_status))),
    )
    carriedError.value = null
  } catch (e) {
    carriedError.value = errorText(e, 'โหลดคิวค้างจากวันก่อนไม่สำเร็จ')
  }
}
watch(board, loadCarried, { immediate: true })
const isCarried = (r: Row) => !!board.value && r.order.business_date < board.value.business_date
const shortThaiDate = (d: string) =>
  new Date(`${d}T12:00:00+07:00`).toLocaleDateString('th-TH', { day: 'numeric', month: 'short', timeZone: 'Asia/Bangkok' })

const rows = computed<Row[]>(() =>
  [...carried.value, ...(board.value?.orders ?? [])].flatMap((o) => o.items.map((i) => ({ ...i, order: o }))),
)
// คิวที่เพิ่งสร้างจากหน้าร้าน (?new=id,id) — แสดงเลขคิวให้แจ้งลูกค้า และไฮไลต์การ์ด
const route = useRoute()
const newIds = computed(() => new Set(String(route.query.new ?? '').split(',').filter(Boolean)))

// การเก็บเงินอยู่ที่หน้านี้ (เลิกใช้หน้าชำระเงินแยก): นวดเสร็จแต่บิลยังไม่ PAID = "รอชำระเงิน" ค้างในคอลัมน์กำลังให้บริการ
const finance = ref<FinanceBoard | null>(null)
// โหลดไม่สำเร็จ → ไม่รู้ว่าใครจ่ายแล้ว (ทุกคิวที่เสร็จจะดูเหมือนรอชำระ) จึงต้องแจ้ง และคงข้อมูลเดิมไว้แทนการล้างทิ้ง
const financeError = ref<string | null>(null)
async function loadFinance() {
  if (!activeBranch.value) return
  try {
    finance.value = (await must(supabase.rpc('pos_finance_board', { p_branch_id: activeBranch.value.branch_id }))) as unknown as FinanceBoard | null
    financeError.value = null
  } catch (e) {
    financeError.value = errorText(e, 'โหลดสถานะการเงินไม่สำเร็จ')
  }
}
watch(() => [board.value, activeBranch.value?.branch_id], loadFinance, { immediate: true })
const paidOrders = computed(() => new Set((finance.value?.invoices ?? []).filter((i) => i.status === 'PAID').map((i) => i.service_order_id)))
// นวดเสร็จแล้วแต่ยังไม่จ่าย (ออเดอร์ที่ยกเลิกไม่นับ)
const awaitingPayment = (r: Row) => r.queue_status === 'COMPLETED' && r.order.status !== 'CANCELLED' && !paidOrders.value.has(r.order.order_id)
// ทิปที่ยังไม่จ่ายหมอ (ย้ายมาจากหน้าร้าน) · หมอประจำ = เฉพาะเงินสด (โอนเข้ารอบจ่าย) · หมอวิ่ง = ทุกวิธี
async function payOutTips(t: FinanceBoard['unpaid_cash_tips'][number]) {
  if (!activeBranch.value || !(await confirm({ title: `จ่ายทิปให้ ${t.nickname}?`, description: `จ่าย ${formatBaht(Number(t.amount))}`, confirmText: 'จ่ายทิป' }))) return
  try {
    const p_branch_id = activeBranch.value.branch_id
    await must(t.employee_id
      ? supabase.rpc('pos_pay_out_tips', { p_branch_id, p_employee_id: t.employee_id })
      : supabase.rpc('pos_pay_out_walkin_tips', { p_branch_id, p_freelance_name: t.freelance_name! }))
    ok(`จ่ายทิปให้ ${t.nickname} แล้ว`)
    await loadFinance()
  } catch (e) {
    fail(e)
  }
}
// บิลค้างจากวันก่อน (ไม่อยู่ในกระดานวันนี้)
const earlierUnpaid = computed(() => {
  const today = new Set((board.value?.orders ?? []).map((o) => o.order_id))
  return (finance.value?.invoices ?? []).filter((i) => !today.has(i.service_order_id) && ['ISSUED', 'PARTIALLY_PAID'].includes(i.status))
})

type ColumnKey = 'waiting' | 'service' | 'done' | 'active'
const columns: Array<{ key: ColumnKey; title: string }> = [
  // CALLED/ACCEPTED = คิวที่เรียกแบบเดิม (ก่อน migration 033) แสดงรวมกับรอเรียก
  { key: 'waiting', title: 'รอเรียก' },
  { key: 'service', title: 'กำลังนวด / รอชำระ' },
  { key: 'done', title: 'เสร็จ / ยกเลิก' },
]
function columnOf(r: Row): Exclude<ColumnKey, 'active'> {
  if (isWaiting(r.queue_status)) return 'waiting'
  if (r.queue_status === 'IN_SERVICE' || awaitingPayment(r)) return 'service'
  return 'done'
}
const byColumn = (key: ColumnKey) =>
  rows.value
    .filter((r) => (key === 'active' ? columnOf(r) !== 'done' : columnOf(r) === key))
    .sort((a, b) => (key === 'done' ? b.queue_number - a.queue_number : a.queue_number - b.queue_number))

// ---------------------------------------------------------------------------
// รายละเอียดคิว (แตะการ์ด) — อ่านอย่างเดียว · เก็บแค่ id เพื่อให้ข้อมูลตามกระดานล่าสุด
// ---------------------------------------------------------------------------
const detailId = ref<string | null>(null)
const detail = computed(() => rows.value.find((r) => r.queue_id === detailId.value) ?? null)
const statusLabel: Record<QueueStatus, string> = {
  WAITING: 'รอเรียก', CALLED: 'เรียกแล้ว', ACCEPTED: 'หมอรับแล้ว', IN_SERVICE: 'กำลังนวด', COMPLETED: 'นวดเสร็จ', CANCELLED: 'ยกเลิก',
}
// ลูกค้าจ่ายด้วยอะไร (เงินสด / โอน) ต่อออเดอร์ — แสดงบนการ์ดคิวที่เสร็จแล้ว
const payMethods = ref(new Map<string, string>())
watch(finance, async (board) => {
  const bills = (board?.invoices ?? []).filter((i) => !['DRAFT', 'VOID'].includes(i.status))
  if (!bills.length) return void (payMethods.value = new Map())
  const { data, error } = await supabase.from('payments').select('invoice_id, method')
    .in('invoice_id', bills.map((i) => i.invoice_id)).eq('status', 'SUCCESS')
  if (error) return // คงของเดิมไว้ รอบรีเฟรชถัดไปโหลดใหม่
  const map = new Map<string, string>()
  for (const bill of bills) {
    const labels = (data ?? []).filter((p) => p.invoice_id === bill.invoice_id).map((p) => paymentMethodLabels[p.method as PaymentMethod])
    if (labels.length) map.set(bill.service_order_id, [...new Set([...(map.get(bill.service_order_id)?.split(' + ') ?? []), ...labels])].join(' + '))
  }
  payMethods.value = map
})

// บิลของออเดอร์ที่ยังใช้อยู่ (ไม่นับร่างและบิลที่ถูกยกเลิก)
const detailInvoice = computed(() =>
  (finance.value?.invoices ?? []).find((i) => i.service_order_id === detail.value?.order.order_id && !['DRAFT', 'VOID'].includes(i.status)),
)
const detailFields = computed(() => {
  const r = detail.value
  if (!r) return []
  const fuel = Number(r.therapist?.fuel_amount ?? 0)
  const group = activeItems(r.order)
  return [
    ['วันที่', shortThaiDate(r.order.business_date)],
    ['ค่าน้ำมันหมอวิ่ง', fuel > 0 ? formatBaht(fuel) : null],
    ['ลูกค้า', [r.order.customer_name ?? 'ลูกค้าทั่วไป', r.order.phone_masked].filter(Boolean).join(' · ')],
    ['มาด้วยกัน', group.length > 1 ? `${group.length} คน (${groupLabel(r.order)})` : null],
    ['ช่องทาง', r.order.booking_code ? `จองล่วงหน้า ${r.order.booking_code}` : 'หน้าร้าน'],
    ['นัดเวลา', `${bangkokTime(r.planned_starts_at)}–${bangkokTime(r.planned_ends_at)} น.`],
    ['หมายเหตุ', r.order.note],
    ['เหตุผลที่ยกเลิก', r.queue_status === 'CANCELLED' ? r.cancel_reason : null],
  ].filter((f): f is [string, string] => !!f[1])
})

// สลิปของบิล: โหลดเมื่อเปิดหน้าต่าง แสดงเป็นรูปย่อ แตะดูรูปเต็มซ้อนในหน้าเดิม
const detailSlips = ref<Array<{ id: string; url: string }>>([])
const viewingSlip = ref<string | null>(null)
watch(() => detailInvoice.value?.invoice_id, async (id) => {
  detailSlips.value = []
  viewingSlip.value = null
  if (!id) return
  try {
    const bill = (await must(supabase.rpc('pos_invoice', { p_invoice_id: id }))) as unknown as InvoiceView
    const paths = Object.values(await fetchPaymentSlips(supabase, bill.payments)).flat()
    const slips = await Promise.all(paths.map(async (path) => ({
      id: path,
      url: (await callEdge<{ url: string }>('payment-slip-url', { slip_path: path })).url,
    })))
    if (detailInvoice.value?.invoice_id === id) detailSlips.value = slips
  } catch {
    // ไม่มีรูปย่อก็ยังดูสลิปได้จากปุ่ม “รายละเอียดบิล”
  }
})

// สถานะ (ป้ายสีบนหัว) และเวลาจริงของคิว เรียงตามลำดับที่เกิด
const detailStatus = computed(() => {
  const r = detail.value
  if (!r) return { text: '', tone: '' }
  if (r.queue_status === 'CANCELLED') return { text: statusLabel.CANCELLED, tone: 'bg-danger-soft text-danger-ink' }
  if (awaitingPayment(r)) return { text: `${statusLabel[r.queue_status]} · รอชำระเงิน`, tone: 'bg-pending-soft text-pending-ink' }
  if (r.queue_status === 'COMPLETED') return { text: statusLabel.COMPLETED, tone: 'bg-success-soft text-success-ink' }
  return { text: statusLabel[r.queue_status], tone: 'bg-secondary text-heading' }
})
const detailTimes = computed(() => {
  const r = detail.value
  if (!r) return []
  return [
    { label: 'เปิดคิว', at: r.order.created_at },
    { label: 'เริ่มนวด', at: r.started_at },
    { label: 'นวดเสร็จ', at: r.completed_at },
  ].map((t) => ({ label: t.label, time: t.at ? bangkokTime(t.at) : null }))
})

// ---------------------------------------------------------------------------
// เจ้าของร้านแก้คิวที่นวดเสร็จแล้ว (QueueEditDialog) · คิววันก่อนเลือกจากหน้าต่าง "แก้คิววันก่อน"
// ---------------------------------------------------------------------------
const editTarget = ref<{ id: string; title: string } | null>(null)
function openEdit(queueId: string, queueNumber: number) {
  detailId.value = null
  editTarget.value = { id: queueId, title: `คิว ${formatQueueNumber(queueNumber)}` }
}
function onEdited() {
  load()
  loadFinance()
  if (pastDialog.value) loadPast() // หน้าต่างคิววันก่อนยังเปิดอยู่ข้างหลัง
}
const pastDialog = ref(false)
const pastDate = ref('')
const pastRows = ref<Row[]>([])
const pastError = ref<string | null>(null)
const pastLoading = ref(false)
async function loadPast() {
  const date = pastDate.value
  pastRows.value = []
  pastError.value = null
  const branchId = activeBranch.value?.branch_id
  if (!pastDialog.value || !date || !branchId) return
  pastLoading.value = true
  try {
    const b = (await must(supabase.rpc('pos_board', { p_branch_id: branchId, p_date: date }))) as unknown as PosBoard
    if (pastDate.value !== date) return
    pastRows.value = b.orders
      .flatMap((o) => o.items.map((i) => ({ ...i, order: o })))
      .filter((r) => r.queue_status === 'COMPLETED')
      .sort((a, c) => a.queue_number - c.queue_number)
  } catch (e) {
    pastError.value = errorText(e, 'โหลดคิวไม่สำเร็จ')
  } finally {
    if (pastDate.value === date) pastLoading.value = false
  }
}
watch([pastDate, pastDialog], loadPast)
// เปิดมาที่เมื่อวาน แล้วกด ‹ › เลื่อนวันได้
function openPast() {
  pastDate.value = addDays(board.value?.business_date ?? bangkokToday(), -1)
  pastDialog.value = true
}

// มีเมนูรอง (⋯) ไหม — ซ่อนปุ่มเมื่อไม่มีอะไรให้ทำ
const hasMore = (r: Row) =>
  r.queue_status === 'IN_SERVICE' ||
  ['WAITING', 'CALLED', 'ACCEPTED'].includes(r.queue_status) ||
  (r.queue_status === 'COMPLETED' && canUndoComplete(r)) ||
  awaitingPayment(r) ||
  canMerge(r)

function minutesLeft(r: Row): number | null {
  if (r.queue_status !== 'IN_SERVICE' || !r.started_at) return null
  return Math.round((new Date(r.started_at).getTime() + r.duration_minutes * 60_000 - now.value) / 60_000)
}

const isOverdue = (r: Row) => (minutesLeft(r) ?? 0) < -QUEUE_OVERDUE_MINUTES
const withinUndo = (iso: string | null) => !!iso && now.value - new Date(iso).getTime() < QUEUE_UNDO_MINUTES * 60_000
// ย้อนจบ: พนักงานภายใน 15 นาที · เจ้าของร้านตลอดวัน ถ้ายังไม่รับเงิน (บิลที่รับเงินแล้วต้องยกเลิกบิลก่อน)
const canUndoComplete = (r: Row) =>
  r.queue_status === 'COMPLETED' && (withinUndo(r.completed_at) || (isOwner.value && !isCarried(r) && awaitingPayment(r)))
const queueNo = (id: string | null) => {
  const r = rows.value.find((x) => x.queue_id === id)
  return r ? formatQueueNumber(r.queue_number) : ''
}
const extendItems = computed(() =>
  catalog.value.map((c) => ({ value: c.option_id, title: c.name + ' ' + formatDuration(c.duration_minutes) + ' · ' + formatBaht(Number(c.price)) })),
)

async function act(r: Row, fn: () => PromiseLike<{ data: unknown; error: unknown }>, done: string) {
  busy.value = r.queue_id
  try {
    await must(fn())
    ok(done)
    await load()
  } catch (e) {
    fail(e)
  } finally {
    busy.value = null
  }
}

// จบบริการ → ไปหน้าชำระเงินของลูกค้าคนนั้นทันที
//   (ถ้าลูกค้ายังมีคิวอื่นรอ/กำลังทำอยู่ เช่นบริการที่เพิ่มไว้ซึ่งเริ่มต่อให้อัตโนมัติ จะอยู่หน้าคิวต่อ)
async function complete(r: Row) {
  if (!(await confirm({ title: `จบบริการคิว ${formatQueueNumber(r.queue_number)}?`, description: r.service_name, confirmText: 'จบบริการ' }))) return
  busy.value = r.queue_id
  try {
    const order = (await must(supabase.rpc('queue_complete', { p_queue_id: r.queue_id }))) as unknown as PosOrder
    const pending = order.items.some((i) => ['WAITING', 'CALLED', 'ACCEPTED', 'IN_SERVICE'].includes(i.queue_status))
    if (!pending) {
      await navigateTo(`/checkout/${order.order_id}`)
      return
    }
    ok(`จบบริการคิว ${formatQueueNumber(r.queue_number)} แล้ว · ลูกค้ายังมีคิวอื่นอยู่`)
    await load()
  } catch (e) {
    fail(e)
  } finally {
    busy.value = null
  }
}

// ---------------------------------------------------------------------------
// เรียกคิว / เปลี่ยนหมอ
// ---------------------------------------------------------------------------
const callDialog = ref(false)
const callRow = ref<Row | null>(null)
const offShift = ref<{ therapist: PosTherapist; text: string } | null>(null)
// เรียกคิว: เลือกประเภทหมอ — หมอวิ่งกรอกชื่อ + ค่าน้ำมัน (บันทึกเป็นรายจ่ายของร้าน)
const callKind = ref<'regular' | 'freelance'>('regular')
const freelance = reactive({ name: '', fuel: false })
// สลับประเภทหมอ = ล้างสิ่งที่ค้างจากอีกแท็บ: หมอประจำที่รอยืนยัน (ยังไม่เช็คชื่อ) / ชื่อหมอวิ่งที่พิมพ์ไว้
watch(callKind, (kind) => {
  offShift.value = null
  if (kind === 'regular') Object.assign(freelance, { name: '', fuel: fuelTicked() })
})
// ค่าน้ำมันต่อครั้ง: เจ้าของร้านตั้งที่ “ตั้งค่าบริษัท” (company_settings.freelance_fuel_amount)
const fuelSetting = ref(0)
// ติ๊ก “มีค่าน้ำมัน” ไว้ล่วงหน้า (ตั้งที่ตั้งค่าบริษัท)
const fuelDefault = ref(true)
const fuelTicked = () => fuelDefault.value && fuelSetting.value > 0
// โหลดไม่สำเร็จ ≠ เจ้าของร้านยังไม่ได้ตั้ง: ต้องบอก ไม่งั้นช่องค่าน้ำมันเทาและหมอวิ่งไม่ได้ค่าน้ำมันโดยไม่รู้สาเหตุ
const fuelError = ref(false)
async function loadFuelSetting() {
  if (!company.value) return
  const { data, error } = await supabase.from('company_settings').select('*').eq('company_id', company.value.company_id).maybeSingle()
  fuelError.value = !!error
  if (!error) {
    fuelSetting.value = Number(data?.freelance_fuel_amount ?? 0)
    fuelDefault.value = data?.freelance_fuel_default ?? true
  }
  if (!error) freelance.fuel = fuelTicked()
}
const isHandover = computed(() => callRow.value?.queue_status === 'IN_SERVICE')

function openCall(r: Row) {
  callRow.value = r
  offShift.value = null
  callKind.value = 'regular'
  Object.assign(freelance, { name: '', fuel: fuelTicked() })
  callDialog.value = true
  loadFuelSetting()
}

const canCallFreelance = computed(() => freelance.name.trim().length > 0 && (!freelance.fuel || fuelSetting.value > 0))

async function callStart(args: { employeeId?: string; confirmOffShift?: boolean; therapist?: PosTherapist }) {
  const r = callRow.value
  if (!r) return
  const isFreelance = !args.employeeId
  busy.value = r.queue_id
  try {
    const { error: err } = await supabase.rpc('queue_call_start', {
      p_queue_id: r.queue_id,
      p_employee_id: args.employeeId ?? null,
      p_confirm_off_shift: args.confirmOffShift ?? false,
      p_freelance_name: isFreelance ? freelance.name.trim() : null,
      p_with_fuel: isFreelance && freelance.fuel,
    })
    if (err) {
      if ((err as { hint?: string }).hint === 'OFF_SHIFT' && args.therapist) {
        offShift.value = { therapist: args.therapist, text: err.message }
        return
      }
      throw err
    }
    callDialog.value = false
    const who = isFreelance ? `หมอวิ่ง ${freelance.name.trim()}` : args.therapist?.nickname ?? ''
    ok(`เริ่มบริการคิว ${formatQueueNumber(r.queue_number)} · ${who}${isFreelance && freelance.fuel ? ` · ค่าน้ำมัน ${formatBaht(fuelSetting.value)}` : ''}`)
    await load()
  } catch (e) {
    fail(e)
  } finally {
    busy.value = null
  }
}

const therapists = computed(() => board.value?.therapists ?? [])

async function pick(t: PosTherapist, confirmOffShift = false) {
  const r = callRow.value
  if (!r) return
  if (r.queue_status !== 'IN_SERVICE') return callStart({ employeeId: t.employee_id, confirmOffShift, therapist: t })
  const changing = !!r.therapist
  busy.value = r.queue_id
  try {
    const { error: err } = r.queue_status === 'IN_SERVICE'
      ? await supabase.rpc('queue_handover', {
          p_queue_id: r.queue_id,
          p_employee_id: t.employee_id,
          p_reason: 'เปลี่ยนหมอ',
          p_confirm_off_shift: confirmOffShift,
        })
      : await supabase.rpc('queue_call', {
          p_queue_id: r.queue_id,
          p_employee_id: t.employee_id,
          p_confirm_off_shift: confirmOffShift,
          p_reason: changing ? 'เปลี่ยนหมอ' : null,
        })
    if (err) {
      if ((err as { hint?: string }).hint === 'OFF_SHIFT') {
        offShift.value = { therapist: t, text: err.message }
        return
      }
      throw err
    }
    callDialog.value = false
    ok(`เรียกคิว ${formatQueueNumber(r.queue_number)} ให้${t.nickname}แล้ว`)
    await load()
  } catch (e) {
    fail(e)
  } finally {
    busy.value = null
  }
}

// ---------------------------------------------------------------------------
// ยกเลิกคิว
// ---------------------------------------------------------------------------
const cancelDialog = ref(false)
const cancelRow = ref<Row | null>(null)

function openCancel(r: Row) {
  cancelRow.value = r
  cancelDialog.value = true
}

async function submitCancel() {
  const r = cancelRow.value
  if (!r) return
  await act(r, () => supabase.rpc('queue_cancel', { p_queue_id: r.queue_id, p_reason: 'ยกเลิกคิว' }),
    `ยกเลิกคิว ${formatQueueNumber(r.queue_number)} แล้ว`)
  cancelDialog.value = false
}

// ---------------------------------------------------------------------------
// ย้อนเริ่ม / ย้อนจบ (ภายใน 15 นาที)
// ---------------------------------------------------------------------------
const undoDialog = ref(false)
const undoRow = ref<Row | null>(null)
const undoKind = computed(() => (undoRow.value?.queue_status === 'COMPLETED' ? 'complete' : 'start'))

function openUndo(r: Row) {
  undoRow.value = r
  undoDialog.value = true
}

async function submitUndo() {
  const r = undoRow.value
  if (!r) return
  const fn = undoKind.value === 'complete' ? 'queue_undo_complete' : 'queue_undo_start'
  await act(r, () => supabase.rpc(fn, { p_queue_id: r.queue_id, p_reason: 'ย้อนคิว' }),
    'ย้อนคิว ' + formatQueueNumber(r.queue_number) + ' แล้ว')
  undoDialog.value = false
}

// ---------------------------------------------------------------------------
// เปลี่ยนเวลา: บริการเดิม เพิ่มหรือลดระยะเวลา (ไม่สร้างรายการใหม่ — queue_add_time)
// ---------------------------------------------------------------------------
type TimeOption = { option_id: string; duration_minutes: number; price: number; extra: number }
const timeDialog = ref(false)
const timeRow = ref<Row | null>(null)
const timeOptions = ref<TimeOption[]>([])
const timeOption = ref<string | null>(null)
const timeError = ref<string | null>(null)
const timeLoading = ref(false)
const timeItems = computed(() =>
  timeOptions.value.map((o) => ({
    value: o.option_id,
    title: `${formatDuration(o.duration_minutes)} · ${formatBaht(Number(o.price))}${Number(o.extra) > 0 ? ` (เพิ่ม ${formatBaht(Number(o.extra))})` : Number(o.extra) < 0 ? ` (ลด ${formatBaht(-Number(o.extra))})` : ''}`,
  })),
)
async function openAddTime(r: Row) {
  timeRow.value = r
  timeOptions.value = []
  timeOption.value = null
  timeError.value = null
  timeLoading.value = true
  timeDialog.value = true
  try {
    const data = (await must(supabase.rpc('queue_add_time_options', { p_queue_id: r.queue_id }))) as unknown as TimeOption[]
    if (timeRow.value?.queue_id === r.queue_id) timeOptions.value = data
  } catch (e) {
    timeError.value = (e as { code?: string }).code === 'PGRST202'
      ? 'ยังเปลี่ยนเวลาไม่ได้: ฐานข้อมูลยังไม่ได้อัปเดต (migration 089)'
      : errorText(e, 'โหลดระยะเวลาไม่สำเร็จ')
  } finally {
    timeLoading.value = false
  }
}
async function submitAddTime() {
  const r = timeRow.value
  const option = timeOption.value
  if (!r || !option) return
  await act(r, () => supabase.rpc('queue_add_time', { p_queue_id: r.queue_id, p_option_id: option }),
    'เปลี่ยนเวลาคิว ' + formatQueueNumber(r.queue_number) + ' แล้ว')
  timeDialog.value = false
}

// ---------------------------------------------------------------------------
// เพิ่มบริการ (รายการใหม่ หมอคนเดิม เริ่มต่อทันทีเมื่อจบรายการเดิม)
// ---------------------------------------------------------------------------
const extendDialog = ref(false)
const extendRow = ref<Row | null>(null)
const extendOption = ref<string | null>(null)
const catalog = ref<CatalogRow[]>([])
let extendKey = newIdempotencyKey()

async function openExtend(r: Row) {
  extendRow.value = r
  extendOption.value = null
  extendKey = newIdempotencyKey()
  extendDialog.value = true
  const { data } = await supabase
    .from('v_public_branch_services')
    .select('*')
    .eq('branch_id', activeBranch.value!.branch_id)
    .order('category_sort_order').order('sort_order').order('duration_minutes')
  catalog.value = (data ?? []) as CatalogRow[]
}

async function submitExtend() {
  const r = extendRow.value
  const option = extendOption.value
  if (!r || !option) return
  await act(r, () => supabase.rpc('queue_extend', { p_queue_id: r.queue_id, p_option_id: option, p_idempotency_key: extendKey }),
    'เพิ่มบริการให้คิว ' + formatQueueNumber(r.queue_number) + ' แล้ว')
  extendDialog.value = false
}

// ---------------------------------------------------------------------------
// หมอกดคิวของตัวเองด้วย PIN (ไม่ต้อง logout คนหน้าร้าน) — ใช้ได้บนเครื่องที่ผูกกับสาขาเท่านั้น
// ---------------------------------------------------------------------------
const device = useStaffDevice()
const { call: callEdge } = useEdgeFunction()
const pinDialog = ref(false)
const pinRow = ref<Row | null>(null)
const pinError = ref<string | null>(null)
const pinLoading = ref(false)
const pinPad = ref<{ reset: () => void } | null>(null)
const pinActionLabel = { ACCEPT: 'รับ', START: 'เริ่ม', COMPLETE: 'จบ' } as const
const pinAction = (r: Row): keyof typeof pinActionLabel =>
  r.queue_status === 'CALLED' ? 'ACCEPT' : r.queue_status === 'ACCEPTED' ? 'START' : 'COMPLETE'

function openPin(r: Row) {
  pinRow.value = r
  pinError.value = null
  pinDialog.value = true
}

async function submitPin(pin: string) {
  const r = pinRow.value
  if (!r?.therapist || !device.token.value) return
  pinLoading.value = true
  pinError.value = null
  try {
    await callEdge('queue-pin-action', {
      device_token: device.token.value,
      user_id: r.therapist.user_id,
      pin,
      queue_id: r.queue_id,
      action: pinAction(r),
    })
    pinDialog.value = false
    ok(r.therapist.nickname + ' ' + pinActionLabel[pinAction(r)] + 'คิว ' + formatQueueNumber(r.queue_number) + ' แล้ว')
    await load()
  } catch (e) {
    const data = (e as { data?: { error_code?: string; message?: string } }).data
    pinError.value = data?.message ?? device.errorMessage(e).message
    pinPad.value?.reset()
  } finally {
    pinLoading.value = false
  }
}

// ---------------------------------------------------------------------------
// ลงเวลาเข้า/ออกงานด้วย PIN (ใช้ตัดสินประกันมือของหมอประจำ)
// ---------------------------------------------------------------------------
type AttendanceToday = { employee_id: string; user_id: string; nickname: string; clock_in_at: string | null; clock_out_at: string | null }
const clockDialog = ref(false)
const clockList = ref<AttendanceToday[]>([])
const clockWho = ref<AttendanceToday | null>(null)
const clockError = ref<string | null>(null)
const clockLoading = ref(false)
const clockPad = ref<{ reset: () => void } | null>(null)

async function openClock() {
  clockWho.value = null
  clockError.value = null
  clockDialog.value = true
  if (!activeBranch.value) return
  const { data } = await supabase.rpc('branch_attendance_today', { p_branch_id: activeBranch.value.branch_id })
  clockList.value = (data ?? []) as unknown as AttendanceToday[]
}

async function submitClock(pin: string) {
  const who = clockWho.value
  if (!who || !device.token.value) return
  const action = who.clock_in_at ? 'CLOCK_OUT' : 'CLOCK_IN'
  clockLoading.value = true
  clockError.value = null
  try {
    await callEdge('queue-pin-action', { device_token: device.token.value, user_id: who.user_id, pin, action })
    clockDialog.value = false
    ok(`${who.nickname} ลงเวลา${action === 'CLOCK_IN' ? 'เข้า' : 'ออก'}งานแล้ว`)
  } catch (e) {
    const data = (e as { data?: { message?: string } }).data
    clockError.value = data?.message ?? device.errorMessage(e).message
    clockPad.value?.reset()
  } finally {
    clockLoading.value = false
  }
}
</script>

<template>
  <div>
    <PageHeader title="คิววันนี้">
      <template #actions>
        <Button v-if="device.token.value" variant="outline" @click="openClock"><Clock /> ลงเวลา</Button>
        <Button v-if="isOwner" variant="outline" @click="openPast"><History /> แก้คิววันก่อน</Button>
      </template>
    </PageHeader>

    <MessageAlert :message="message" class="mb-4" @close="message = null" />
    <Alert v-if="financeError" variant="warning" class="mb-4">
      <AlertDescription>{{ financeError }} — สถานะ “จ่ายแล้ว/รอชำระเงิน” ของคิวอาจไม่ตรง รีเฟรชหน้านี้อีกครั้ง</AlertDescription>
    </Alert>
    <Alert v-if="error" variant="destructive" class="mb-4"><AlertDescription>{{ error }}</AlertDescription></Alert>
    <Alert v-if="carriedError" variant="destructive" class="mb-4"><AlertDescription>{{ carriedError }}</AlertDescription></Alert>
    <Alert v-if="carried.length" variant="warning" class="mb-4"><AlertDescription>มีคิวค้างจากวันก่อน · คิวที่นวดแล้วกด “นวดเสร็จแล้ว” แล้วรับเงิน · คิวที่ยังไม่เริ่มนวดให้ “ยกเลิกคิว” ในเมนู ⋮</AlertDescription></Alert>
    <LoadingBar v-if="loading" class="mb-3" />

    <!-- ทิปที่ยังไม่จ่ายหมอ -->
    <div v-if="finance?.unpaid_cash_tips.length" class="mb-4 flex flex-wrap items-center gap-2 rounded-xl bg-pending-soft px-4 py-3">
      <span class="mr-1 text-[15px] font-medium text-pending-ink">ทิปที่ยังไม่จ่ายหมอ:</span>
      <Button v-for="t in finance.unpaid_cash_tips" :key="t.employee_id ?? `walk-${t.freelance_name}`" size="sm" variant="outline" @click="payOutTips(t)">
        จ่าย {{ t.nickname }}{{ t.employee_id ? '' : ' (หมอวิ่ง)' }} <span class="num">{{ formatBaht(Number(t.amount)) }}</span>
      </Button>
    </div>

    <!-- บิลค้างชำระจากวันก่อน -->
    <div v-if="earlierUnpaid.length" class="mb-4 flex flex-wrap items-center gap-2 rounded-xl bg-pending-soft px-4 py-3">
      <span class="mr-1 text-[15px] font-medium text-pending-ink">ค้างชำระจากวันก่อน:</span>
      <Button v-for="i in earlierUnpaid" :key="i.invoice_id" as-child size="sm" variant="outline">
        <NuxtLink :to="`/checkout/${i.service_order_id}`">
          {{ i.customer_name ?? 'ลูกค้าทั่วไป' }} <span class="num">{{ formatBaht(Number(i.balance)) }}</span>
        </NuxtLink>
      </Button>
    </div>

    <!-- มือถือ/แท็บเล็ต: แสดงทีละคอลัมน์เป็นแท็บ (จอใหญ่แสดงครบทุกคอลัมน์) -->
    <SegmentedControl
      v-model="mobileTab"
      :items="[
        { value: 'active', label: `คิวตอนนี้ (${byColumn('active').length})` },
        { value: 'done', label: `เสร็จ / ยกเลิก (${byColumn('done').length})` },
      ]"
      label="สถานะคิว"
      class="mb-4 sm:flex sm:w-full sm:[&>button]:flex-1 lg:hidden"
    />

    <!-- grid-cols-1 ทุกชั้น: คอลัมน์ต้องไม่ขยายตามข้อความยาวจนล้นจอมือถือ -->
    <div class="grid grid-cols-1 items-start gap-4 lg:grid-cols-3">
      <section
        v-for="c in panels"
        :key="c.key"
        class="grid grid-cols-1 content-start gap-2.5 rounded-2xl border border-border bg-muted/40 p-3"
        :aria-labelledby="`col-${c.key}`"
      >
        <!-- หัวคอลัมน์: จุดสีบอกสถานะ + ชื่อ + จำนวน (ป้ายสีเดียวกัน) -->
        <h2 :id="`col-${c.key}`" class="m-0 flex items-center gap-2 px-1 pb-0.5 text-[15px] font-semibold text-heading">
          <span class="size-2.5 shrink-0 rounded-full" :class="columnTone(c.key).dot" aria-hidden="true" />
          {{ c.title }}
          <span class="num ml-auto min-w-7 rounded-full px-2 py-0.5 text-center text-[13px] font-semibold" :class="columnTone(c.key).pill">{{ byColumn(c.key).length }}</span>
        </h2>
        <p v-if="!byColumn(c.key).length" class="m-0 flex flex-col items-center gap-1.5 rounded-xl bg-card/70 px-3 py-6 text-center text-sm text-muted-foreground">
          <component :is="columnTone(c.key).icon" class="size-5 text-muted-soft" aria-hidden="true" />
          {{ columnTone(c.key).empty }}
        </p>
        <!-- คิวที่มาด้วยกัน (ออเดอร์เดียวกัน) อยู่ในกรอบเดียว · มาคนเดียว = การ์ดเดี่ยว -->
        <div
          v-for="g in groupsOf(c.key)"
          :key="g.orderId"
          :class="g.rows.length > 1 ? 'grid grid-cols-1 gap-1.5 rounded-xl border border-dashed border-brand-accent/60 bg-card/40 p-1.5' : 'contents'"
        >
        <p v-if="g.rows.length > 1" class="m-0 flex flex-wrap items-center gap-x-2 px-1.5 pt-0.5 text-sm font-medium text-heading">
          <Users class="size-4 text-brand-accent" aria-hidden="true" /> มาด้วยกัน {{ g.rows.length }} คน
          <span class="font-normal text-muted-foreground">· {{ g.rows[0]!.order.customer_name ?? 'ลูกค้าทั่วไป' }} · คิว <span class="num">{{ formatQueueNumber(g.rows[0]!.queue_number) }}–{{ formatQueueNumber(g.rows[g.rows.length - 1]!.queue_number) }}</span></span>
        </p>
        <!-- การ์ดคิวแบบกะทัดรัด: แถวบน = เลขคิว | บริการ | สถานะ/⋮ · แถวล่าง = หมอ · เวลา · ปุ่มหลัก -->
        <article
          v-for="r in g.rows"
          :key="r.queue_id"
          :data-drop-id="r.queue_id"
          @pointerdown="canMerge(r) && holdDrag($event, r.queue_id)"
          class="grid grid-cols-1 gap-2 rounded-lg border bg-card px-3 py-2.5"
          :class="[canMerge(r) ? 'select-none [-webkit-touch-callout:none]' : '', overId === r.queue_id ? 'outline-3 outline-primary' : '', dragId === r.queue_id ? 'opacity-50' : '', isOverdue(r) ? 'border-danger ring-1 ring-danger/40' : newIds.has(r.queue_id) ? 'border-primary ring-2 ring-primary/30' : 'border-border', c.key === 'done' ? 'bg-muted/60' : '']"
        >
          <div class="flex items-center gap-3">
            <!-- ที่จับสำหรับลากไปรวมบิล (คีย์บอร์ดใช้เมนู ⋮ แทน) -->
            <span
              v-if="canMerge(r)"
              class="-mr-2 -ml-2 grid shrink-0 cursor-grab touch-none place-items-center self-stretch px-1 text-muted-soft select-none [-webkit-touch-callout:none]"
              title="ลาก (หรือกดค้างที่การ์ด) ไปวางบนคิวอื่นเพื่อรวมบิล"
              aria-hidden="true"
              @pointerdown.stop="startDrag($event, r.queue_id)"
            ><GripVertical class="size-5" /></span>
            <!-- แตะส่วนนี้ = ดูรายละเอียดคิว -->
            <div
              role="button"
              tabindex="0"
              class="flex min-w-0 flex-1 cursor-pointer items-center gap-3 rounded-md focus-visible:ring-3 focus-visible:ring-ring/50 focus-visible:outline-none"
              :aria-label="`ดูรายละเอียดคิว ${formatQueueNumber(r.queue_number)}`"
              @click="detailId = r.queue_id"
              @keydown.enter.prevent="detailId = r.queue_id"
              @keydown.space.prevent="detailId = r.queue_id"
            >
            <span class="num w-11 shrink-0 text-xl leading-none font-semibold text-heading">{{ formatQueueNumber(r.queue_number) }}</span>
            <div class="min-w-0 flex-1">
              <p class="m-0 text-[15px] leading-snug font-medium text-heading">{{ r.service_name }} {{ formatDuration(r.duration_minutes) }}</p>
              <p class="m-0 text-[13px] leading-snug text-muted-foreground">
                <template v-if="r.therapist">{{ r.therapist.nickname }}{{ r.therapist.is_freelance ? ' (หมอวิ่ง)' : '' }}</template>
                <template v-else-if="g.rows.length === 1">{{ r.order.customer_name ?? 'ลูกค้าทั่วไป' }}</template>
                <template v-else>ยังไม่มีหมอ</template>
                <span v-if="isCarried(r)" class="block font-medium whitespace-nowrap text-danger-ink">ค้างจาก {{ shortThaiDate(r.order.business_date) }}</span>
                <span v-else-if="isOverdue(r)" class="font-medium text-danger-ink"> · เลยเวลา {{ -(minutesLeft(r) ?? 0) }} นาที</span>
                <span v-else-if="minutesLeft(r) !== null" class="text-heading"> · เหลือ <span class="num font-semibold">{{ Math.max(0, minutesLeft(r)!) }}</span> นาที</span>
                <span v-else-if="isWaiting(r.queue_status)"> · เวลา <span class="num">{{ bangkokTime(r.planned_starts_at) }}</span></span>
                <span v-if="r.follows_queue_id"> · ต่อจากคิว <span class="num">{{ queueNo(r.follows_queue_id) }}</span></span>
              </p>
              <!-- นวดเสร็จแล้ว: เวลาที่จบ + ราคาค่าบริการ (ก่อนส่วนลด ไม่รวมทิป) -->
              <p v-if="r.queue_status === 'COMPLETED'" class="m-0 flex flex-wrap items-baseline justify-between gap-x-2 text-[13px] leading-snug text-muted-foreground">
                <span v-if="r.completed_at">เสร็จ <span class="num">{{ bangkokTime(r.completed_at) }}</span> น.</span>
                <span v-if="payMethods.get(r.order.order_id)" class="rounded-full bg-secondary px-2 text-xs font-medium text-heading">{{ payMethods.get(r.order.order_id) }}</span>
                <span class="num ml-auto text-[15px] font-semibold text-heading">{{ formatBaht(Number(r.unit_price)) }}</span>
              </p>
              <p v-if="r.cancel_reason && r.queue_status === 'CANCELLED'" class="m-0 truncate text-[13px] text-danger-ink">ยกเลิก: {{ r.cancel_reason }}</p>
            </div>
            </div>
            <!-- กล่องรวม (มือถือ): ป้ายสถานะ -->
            <span
              v-if="awaitingPayment(r)"
              class="shrink-0 rounded-full bg-pending-soft px-2 py-0.5 text-[13px] font-medium text-pending-ink"
            >รอชำระเงิน</span>
            <span
              v-else-if="c.key === 'active'"
              class="shrink-0 rounded-full px-2 py-0.5 text-[13px] font-medium"
              :class="isWaiting(r.queue_status) ? 'bg-pending-soft text-pending-ink' : 'bg-success-soft text-success-ink'"
            >{{ isWaiting(r.queue_status) ? 'รอเรียก' : 'กำลังนวด' }}</span>
            <!-- เมนูรอง: งานที่ไม่ได้ทำบ่อย -->
            <DropdownMenu v-if="hasMore(r)">
              <DropdownMenuTrigger as-child>
                <Button variant="ghost" size="icon-sm" class="-mr-1.5 shrink-0" :aria-label="`ตัวเลือกเพิ่มเติม คิว ${formatQueueNumber(r.queue_number)}`"><EllipsisVertical /></Button>
              </DropdownMenuTrigger>
              <DropdownMenuContent align="end" class="w-48">
                <template v-if="r.queue_status === 'IN_SERVICE'">
                  <DropdownMenuItem @select="openAddTime(r)">เปลี่ยนเวลา</DropdownMenuItem>
                  <DropdownMenuItem @select="openExtend(r)">เพิ่มบริการ</DropdownMenuItem>
                  <DropdownMenuItem @select="openCall(r)">เปลี่ยนหมอ</DropdownMenuItem>
                  <DropdownMenuItem v-if="device.token.value && r.therapist?.user_id" @select="openPin(r)"><KeyRound /> หมอกด PIN</DropdownMenuItem>
                  <DropdownMenuItem v-if="withinUndo(r.started_at)" @select="openUndo(r)">ย้อนกลับ (ยังไม่เริ่ม)</DropdownMenuItem>
                </template>
                <template v-if="isWaiting(r.queue_status) && !isCarried(r)">
                  <DropdownMenuItem @select="openAddTime(r)">เปลี่ยนเวลา</DropdownMenuItem>
                  <DropdownMenuItem @select="openExtend(r)">เพิ่มบริการ</DropdownMenuItem>
                </template>
                <DropdownMenuItem v-if="canUndoComplete(r)" @select="openUndo(r)">ย้อนเป็นกำลังนวด</DropdownMenuItem>
                <DropdownMenuItem v-if="canMerge(r)" @select="openMerge(r)">
                  <Users /> รวมบิล
                </DropdownMenuItem>
                <DropdownMenuItem
                  v-if="['WAITING', 'CALLED', 'ACCEPTED', 'IN_SERVICE'].includes(r.queue_status) || awaitingPayment(r)"
                  class="text-danger-ink focus:bg-danger-soft focus:text-danger-ink"
                  @select="openCancel(r)"
                >ยกเลิกคิว</DropdownMenuItem>
              </DropdownMenuContent>
            </DropdownMenu>
          </div>

          <Button v-if="isWaiting(r.queue_status)" size="sm" class="w-full" :disabled="busy === r.queue_id" @click="openCall(r)">
            เริ่มนวด (เลือกหมอ)
          </Button>
          <Button v-else-if="r.queue_status === 'IN_SERVICE'" size="sm" variant="secondary" class="w-full" :disabled="busy === r.queue_id" @click="complete(r)">
            นวดเสร็จแล้ว
          </Button>
          <!-- นวดเสร็จแต่ยังไม่จ่าย: ทั้งกลุ่มจ่ายบิลเดียว → ปุ่มอยู่ที่คิวสุดท้ายของกลุ่ม -->
          <Button
            v-else-if="awaitingPayment(r) && r.queue_id === g.rows[g.rows.length - 1]!.queue_id"
            as-child
            size="sm"
            class="w-full"
          >
            <NuxtLink :to="`/checkout/${r.order.order_id}`"><Banknote /> ชำระเงิน{{ g.rows.length > 1 ? ` (${g.rows.length} คน)` : '' }}</NuxtLink>
          </Button>
        </article>
        </div>
      </section>
    </div>

    <!-- ป้ายลอยตามนิ้ว/เมาส์ระหว่างลาก -->
    <div
      v-if="dragRow"
      class="num pointer-events-none fixed z-50 -translate-x-1/2 -translate-y-full rounded-full bg-primary px-3 py-1.5 text-sm font-semibold whitespace-nowrap text-primary-foreground shadow-lg"
      :style="{ left: `${dragPoint.x}px`, top: `${dragPoint.y - 16}px` }"
    >คิว {{ formatQueueNumber(dragRow.queue_number) }} · {{ overId ? 'ปล่อยเพื่อรวมบิล' : 'ลากไปวางบนคิวอื่น' }}</div>

    <!-- รายละเอียดคิว -->
    <Dialog :open="!!detail" @update:open="(v) => !v && (detailId = null)">
      <DialogContent v-if="detail" class="max-h-[90dvh] grid-rows-[auto_minmax(0,1fr)_auto] gap-3 p-4 sm:max-w-md">
        <DialogHeader>
          <DialogTitle>คิว <span class="num">{{ formatQueueNumber(detail.queue_number) }}</span></DialogTitle>
          <DialogDescription>{{ detail.service_name }} {{ formatDuration(detail.duration_minutes) }}</DialogDescription>
        </DialogHeader>
        <div class="-mx-4 grid grid-cols-1 content-start gap-2.5 overflow-y-auto px-4">
          <!-- หมอ · ราคา · สถานะ -->
          <div class="flex items-center gap-2.5 rounded-xl border border-border bg-muted/40 px-3 py-2">
            <span
              class="grid size-8 shrink-0 place-items-center rounded-full bg-card text-sm font-semibold text-primary"
              :class="detail.therapist?.is_freelance && 'border border-dashed border-primary'"
              aria-hidden="true"
            >{{ detail.therapist?.nickname.slice(0, 1) ?? '?' }}</span>
            <div class="min-w-0 flex-1">
              <p class="m-0 truncate text-[15px] font-semibold text-heading">{{ detail.therapist?.nickname ?? 'ยังไม่มีหมอ' }}</p>
              <p v-if="detail.therapist?.is_freelance" class="m-0 text-xs text-brand-accent">หมอวิ่ง</p>
            </div>
            <div class="grid shrink-0 justify-items-end gap-0.5">
              <span class="num text-lg leading-none font-semibold text-heading">{{ formatBaht(Number(detail.unit_price)) }}</span>
              <span class="rounded-full px-2 py-0.5 text-xs font-medium" :class="detailStatus.tone">{{ detailStatus.text }}</span>
            </div>
          </div>

          <!-- เวลาจริง: เปิดคิว → เริ่มนวด → นวดเสร็จ -->
          <ol class="m-0 grid list-none grid-cols-3 p-0 text-center">
            <li v-for="(t, n) in detailTimes" :key="t.label" class="relative grid justify-items-center gap-0.5">
              <span v-if="n" class="absolute top-[5px] right-1/2 h-0.5 w-full" :class="t.time ? 'bg-primary' : 'bg-border'" aria-hidden="true" />
              <span class="relative size-3 rounded-full border-2" :class="t.time ? 'border-primary bg-primary' : 'border-input bg-card'" aria-hidden="true" />
              <span class="num text-sm leading-tight font-semibold text-heading">{{ t.time ?? '-' }}</span>
              <span class="text-xs text-muted-foreground">{{ t.label }}</span>
            </li>
          </ol>

          <dl class="m-0 grid grid-cols-[auto_minmax(0,1fr)] gap-x-4 text-[13px] leading-5">
            <template v-for="[label, value] in detailFields" :key="label">
              <dt class="text-muted-foreground">{{ label }}</dt>
              <dd class="m-0 text-right font-medium break-words text-heading">{{ value }}</dd>
            </template>
          </dl>
          <div v-if="detail.handovers.length" class="grid gap-1.5">
            <h3 class="m-0 text-sm font-semibold text-heading">ประวัติเปลี่ยนหมอ</h3>
            <p v-for="(h, n) in detail.handovers" :key="n" class="m-0 text-sm text-muted-foreground">
              {{ h.nickname }} <span class="num">{{ bangkokTime(h.started_at) }}–{{ bangkokTime(h.ended_at) }}</span> น. · {{ h.reason }}
            </p>
          </div>
          <!-- บิล -->
          <div v-if="detailInvoice" class="grid gap-1.5 rounded-xl border border-dashed border-input p-2">
            <p class="m-0 flex flex-wrap items-baseline justify-between gap-x-3 text-[13px]">
              <span class="text-muted-foreground">เลขที่บิล</span>
              <span class="num font-medium break-all text-heading">{{ detailInvoice.invoice_number ?? '-' }}</span>
            </p>
            <dl class="m-0 grid grid-cols-3 gap-2 text-center">
              <div v-for="m in [
                { label: 'ยอดบิล', value: detailInvoice.total, ink: 'text-heading' },
                { label: 'รับแล้ว', value: detailInvoice.paid_amount, ink: 'text-success-ink' },
                { label: 'ค้างชำระ', value: detailInvoice.balance, ink: Number(detailInvoice.balance) > 0 ? 'text-danger-ink' : 'text-muted-foreground' },
              ]" :key="m.label" class="grid rounded-lg bg-muted/60 px-1 py-1">
                <dt class="text-xs text-muted-foreground">{{ m.label }}</dt>
                <dd class="num m-0 text-sm font-semibold" :class="m.ink">{{ formatBaht(Number(m.value)) }}</dd>
              </div>
            </dl>
            <!-- รูปสลิปใหญ่พอให้อ่านคร่าว ๆ ได้เลย · แตะเพื่อดูเต็มจอ -->
            <div v-if="detailSlips.length" class="grid gap-1.5">
              <button
                v-for="(slip, n) in detailSlips"
                :key="slip.id"
                type="button"
                class="overflow-hidden rounded-lg border border-border bg-muted focus-visible:ring-3 focus-visible:ring-ring/60 focus-visible:outline-none"
                :aria-label="`ดูสลิปรูปที่ ${n + 1}`"
                @click="viewingSlip = slip.url"
              >
                <img :src="slip.url" alt="สลิปโอนเงิน" class="h-56 w-full object-contain">
              </button>
              <p class="m-0 text-center text-xs text-muted-foreground">แตะรูปเพื่อดูเต็มจอ</p>
            </div>
          </div>
        </div>
        <DialogFooter class="grid grid-cols-[repeat(auto-fit,minmax(8rem,1fr))] gap-2">
          <!-- เฉพาะเมื่อมีบิลแล้ว: หน้าชำระเงินจะออกบิลใหม่ให้เองถ้ายังไม่มี -->
          <Button v-if="detailInvoice" as-child class="col-span-full">
            <NuxtLink :to="`/checkout/${detail.order.order_id}`"><Banknote /> รายละเอียดบิล</NuxtLink>
          </Button>
          <Button v-if="isOwner && detail.queue_status === 'COMPLETED'" variant="outline" @click="openEdit(detail.queue_id, detail.queue_number)">
            <Pencil /> แก้ไข
          </Button>
          <Button variant="outline" @click="detailId = null">ปิด</Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>

    <!-- v-if: สร้างตอนแตะรูป จึงอยู่เหนือหน้าต่างรายละเอียด -->
    <ImageViewer v-if="viewingSlip" open title="สลิปโอนเงิน" :note="detailInvoice?.invoice_number ?? undefined" :url="viewingSlip" @close="viewingSlip = null" />

    <!-- แก้คิววันก่อน (เจ้าของร้าน) -->
    <Dialog v-model:open="pastDialog">
      <DialogContent class="max-h-[90dvh] grid-rows-[auto_minmax(0,1fr)_auto] sm:max-w-md">
        <DialogHeader>
          <DialogTitle>แก้คิววันก่อน</DialogTitle>
          <DialogDescription>เลือกวันที่ แล้วแตะคิวที่จะแก้</DialogDescription>
        </DialogHeader>
        <div class="-mx-6 grid grid-cols-1 content-start gap-2 overflow-y-auto px-6">
          <DayStepper v-model="pastDate" />
          <p v-if="pastLoading" class="m-0 text-sm text-muted-foreground">กำลังโหลด…</p>
          <Alert v-else-if="pastError" variant="destructive"><AlertDescription>{{ pastError }}</AlertDescription></Alert>
          <p v-else-if="pastDate && !pastRows.length" class="m-0 text-sm text-muted-foreground">ไม่มีคิวที่นวดเสร็จในวันนี้</p>
          <button
            v-for="r in pastRows"
            :key="r.queue_id"
            type="button"
            class="rounded-lg border border-border px-4 py-3 text-left transition-colors hover:border-primary hover:bg-secondary focus-visible:ring-3 focus-visible:ring-ring/50 focus-visible:outline-none"
            @click="openEdit(r.queue_id, r.queue_number)"
          >
            <span class="block font-medium text-heading">คิว <span class="num">{{ formatQueueNumber(r.queue_number) }}</span> · {{ r.service_name }}</span>
            <span class="block text-sm text-muted-foreground">
              {{ r.therapist?.nickname ?? 'ไม่มีหมอ' }} · {{ r.order.customer_name ?? 'ลูกค้าทั่วไป' }}<template v-if="r.completed_at"> · เสร็จ {{ bangkokTime(r.completed_at) }} น.</template>
            </span>
          </button>
        </div>
        <DialogFooter><Button variant="outline" @click="pastDialog = false">ปิด</Button></DialogFooter>
      </DialogContent>
    </Dialog>

    <!-- อยู่หลังหน้าต่างคิววันก่อน: เปิดซ้อนด้านบน ปิดแล้วกลับไปที่รายการเดิม -->
    <QueueEditDialog :queue-id="editTarget?.id ?? null" :title="editTarget?.title ?? ''" @close="editTarget = null" @saved="onEdited" />

    <!-- รวมบิล -->
    <Dialog v-model:open="mergeDialog">
      <DialogContent class="max-h-[90dvh] grid-rows-[auto_minmax(0,1fr)_auto] sm:max-w-md">
        <DialogHeader>
          <DialogTitle>รวมบิล</DialogTitle>
          <DialogDescription v-if="mergeRow">
            รวม{{ groupLabel(mergeRow.order) }} กับกลุ่มที่เลือก (เลือกได้หลายกลุ่ม · ตอนรับเงินจะรวมเป็นบิลเดียว · เลขคิวไม่เปลี่ยน · กลุ่มที่จ่ายแล้วนับเงินนั้นเป็นการชำระครั้งแรกของบิลรวม)
          </DialogDescription>
        </DialogHeader>
        <div v-if="mergeRow" class="-mx-6 grid content-start gap-2 overflow-y-auto px-6">
          <button
            v-for="o in mergeTargets(mergeRow)"
            :key="o.order_id"
            type="button"
            role="checkbox"
            :aria-checked="mergePicked.includes(o.order_id)"
            class="flex items-center justify-between gap-3 rounded-lg border px-4 py-3 text-left transition-colors hover:border-primary hover:bg-secondary focus-visible:ring-3 focus-visible:ring-ring/50 focus-visible:outline-none disabled:opacity-50"
            :class="mergePicked.includes(o.order_id) ? 'border-primary bg-secondary' : 'border-border'"
            :disabled="!!busy"
            @click="toggleMerge(o.order_id)"
          >
            <span class="min-w-0">
              <span class="block font-medium text-heading">{{ groupLabel(o) }}</span>
              <span class="block truncate text-sm text-muted-foreground">
                {{ paidOrders.has(o.order_id) ? 'จ่ายแล้ว · ' : o.status === 'COMPLETED' ? 'นวดเสร็จแล้ว · ' : '' }}{{ o.customer_name ?? 'ลูกค้าทั่วไป' }} · {{ o.items.filter((i) => i.queue_status !== 'CANCELLED').map((i) => i.service_name).join(', ') }}
              </span>
            </span>
            <Check v-if="mergePicked.includes(o.order_id)" class="size-5 shrink-0 text-primary" />
            <Users v-else class="size-5 shrink-0 text-brand-accent" />
          </button>
        </div>
        <DialogFooter class="gap-2">
          <Button variant="outline" @click="mergeDialog = false">ยกเลิก</Button>
          <Button :disabled="!mergePicked.length || !!busy" @click="mergeRow && merge(mergeRow)">
            <template v-if="mergePicked.length">รวมบิล {{ mergePicked.length + 1 }} กลุ่ม</template><template v-else>รวมบิล</template>
          </Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>

    <!-- เลือกหมอ -->
    <Dialog v-model:open="callDialog">
      <DialogContent class="max-h-[90dvh] grid-rows-[auto_minmax(0,1fr)_auto] sm:max-w-lg">
        <DialogHeader>
          <DialogTitle>
            {{ isHandover ? 'เปลี่ยนหมอ คิว' : 'เริ่มนวด คิว' }}
            <span class="num">{{ callRow ? formatQueueNumber(callRow.queue_number) : '' }}</span>
          </DialogTitle>
          <DialogDescription>
            {{ callRow?.service_name }} {{ callRow ? formatDuration(callRow.duration_minutes) : '' }}
            <template v-if="isHandover"> · ค่าแรงแบ่งตามเวลาที่หมอแต่ละคนทำจริง</template>
            <template v-else> · เลือกหมอ แล้วกดเริ่ม</template>
          </DialogDescription>
        </DialogHeader>
        <div v-if="callRow" class="-mx-6 grid content-start gap-3 overflow-y-auto px-6">
          <SegmentedControl
            v-if="!isHandover"
            v-model="callKind"
            :items="[{ value: 'regular', label: 'หมอประจำ' }, { value: 'freelance', label: 'หมอวิ่ง' }]"
            label="ประเภทหมอ"
          />

          <!-- หมอวิ่ง: กรอกชื่อ + ค่าน้ำมัน (เฉพาะหมอวิ่ง) -->
          <form v-if="!isHandover && callKind === 'freelance'" class="grid gap-4" novalidate @submit.prevent="callStart({})">
            <TextField v-model="freelance.name" label="ชื่อหมอวิ่ง" maxlength="60" autocomplete="off" />
            <div class="grid gap-1.5">
              <CheckboxField
                v-model="freelance.fuel"
                :disabled="fuelSetting <= 0"
                :label="fuelSetting > 0 ? `มีค่าน้ำมัน ${formatBaht(fuelSetting)}` : 'มีค่าน้ำมัน'"
              />
              <p class="m-0 pl-7 text-sm text-muted-foreground">
                <template v-if="fuelError"><span class="text-danger-ink">โหลดค่าน้ำมันไม่สำเร็จ ปิดแล้วเปิดหน้าต่างนี้ใหม่ก่อนเริ่มบริการ</span></template>
                <template v-else-if="fuelSetting > 0">บันทึกเป็นรายจ่ายของร้าน (ค่าน้ำมันหมอวิ่ง)</template>
                <template v-else>เจ้าของร้านยังไม่ได้ตั้งค่าน้ำมันหมอวิ่ง (เมนู “ตั้งค่าบริษัท”)</template>
              </p>
            </div>
            <Button type="submit" :disabled="!canCallFreelance || busy === callRow.queue_id">เริ่มบริการ</Button>
          </form>
          <Alert v-if="offShift" variant="warning">
            <AlertDescription class="grid gap-2">
              <span>{{ offShift.text }}</span>
              <span class="flex justify-end gap-2">
                <Button size="sm" variant="ghost" @click="offShift = null">ไม่ใช่</Button>
                <Button size="sm" @click="pick(offShift.therapist, true)">ยืนยันมอบหมาย</Button>
              </span>
            </AlertDescription>
          </Alert>
          <div v-if="isHandover || callKind === 'regular'" class="grid gap-2 sm:grid-cols-2">
            <button
              v-for="t in therapists"
              :key="t.employee_id"
              type="button"
              :disabled="!!t.busy_queue_number || t.employee_id === callRow.therapist?.employee_id || busy === callRow.queue_id"
              class="flex items-center gap-3 rounded-lg border border-border bg-card px-4 py-3 text-left transition-colors hover:border-primary hover:bg-secondary focus-visible:ring-3 focus-visible:ring-ring/50 focus-visible:outline-none disabled:cursor-not-allowed disabled:opacity-50 disabled:hover:border-border disabled:hover:bg-card"
              @click="pick(t)"
            >
              <span class="size-2.5 shrink-0 rounded-full" :class="t.busy_queue_number ? 'bg-brand-accent' : t.on_shift ? 'bg-success' : 'border border-muted-soft'" aria-hidden="true" />
              <span>
                <span class="block font-medium text-heading">{{ t.nickname }}</span>
                <span class="block text-sm text-muted-foreground">{{ t.busy_queue_number ? `มีคิว ${formatQueueNumber(t.busy_queue_number)}` : t.on_shift ? 'ว่าง · เข้างานแล้ว' : 'ว่าง · ยังไม่เช็คชื่อ' }}</span>
              </span>
            </button>
          </div>
          <p v-if="(isHandover || callKind === 'regular') && !therapists.length" class="m-0 text-sm text-muted-foreground">ไม่มีหมอประจำในสาขานี้ · ใช้แท็บ “หมอวิ่ง”</p>
        </div>
        <DialogFooter><Button variant="outline" @click="callDialog = false">ปิด</Button></DialogFooter>
      </DialogContent>
    </Dialog>

    <!-- ย้อนเริ่ม/จบ -->
    <Dialog v-model:open="undoDialog">
      <DialogContent class="sm:max-w-md">
        <DialogHeader>
          <DialogTitle>{{ undoKind === 'complete' ? 'ย้อนจบบริการ' : 'ย้อนเริ่มบริการ' }} คิว <span class="num">{{ undoRow ? formatQueueNumber(undoRow.queue_number) : '' }}</span></DialogTitle>
          <DialogDescription>
            <template v-if="undoKind === 'complete'">คิวจะกลับมาเป็นกำลังนวด และจองเตียงกลับ · บิลที่ออกไว้แต่ยังไม่จ่ายจะถูกยกเลิก (ออกใหม่ตอนรับเงิน) · {{ isOwner ? 'เจ้าของร้านย้อนได้ตลอดวัน' : `พนักงานย้อนได้ภายใน ${QUEUE_UNDO_MINUTES} นาที` }}</template>
            <template v-else>คิวจะกลับเป็นหมอรับแล้ว (ยังไม่เริ่ม) · ทำได้ภายใน {{ QUEUE_UNDO_MINUTES }} นาที</template>
          </DialogDescription>
        </DialogHeader>
        <form class="grid gap-4" @submit.prevent="submitUndo">
          <DialogFooter class="gap-2">
            <Button type="button" variant="outline" @click="undoDialog = false">ปิด</Button>
            <Button type="submit" :disabled="!undoRow || busy === undoRow.queue_id">ยืนยันย้อน</Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>

    <!-- เปลี่ยนเวลา (บริการเดิม) -->
    <Dialog v-model:open="timeDialog">
      <DialogContent class="sm:max-w-md">
        <DialogHeader>
          <DialogTitle>เปลี่ยนเวลาคิว <span class="num">{{ timeRow ? formatQueueNumber(timeRow.queue_number) : '' }}</span></DialogTitle>
          <DialogDescription v-if="timeRow">
            ตอนนี้ {{ timeRow.service_name }} {{ formatDuration(timeRow.duration_minutes) }} · {{ formatBaht(Number(timeRow.unit_price)) }}
          </DialogDescription>
        </DialogHeader>
        <form class="grid gap-4" @submit.prevent="submitAddTime">
          <p v-if="timeLoading" class="m-0 text-sm text-muted-foreground">กำลังโหลด…</p>
          <Alert v-else-if="timeError" variant="destructive"><AlertDescription>{{ timeError }}</AlertDescription></Alert>
          <p v-else-if="!timeOptions.length" class="m-0 text-sm text-muted-foreground">บริการนี้ไม่มีระยะเวลาอื่นในเมนู</p>
          <SelectField v-else v-model="timeOption" label="เปลี่ยนเป็นเวลา" :items="timeItems" placeholder="เลือกเวลา" />
          <DialogFooter class="gap-2">
            <Button type="button" variant="outline" @click="timeDialog = false">ปิด</Button>
            <Button type="submit" :disabled="!timeOption || !timeRow || busy === timeRow.queue_id">เปลี่ยนเวลา</Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>

    <!-- เพิ่มบริการ -->
    <Dialog v-model:open="extendDialog">
      <DialogContent class="sm:max-w-md">
        <DialogHeader>
          <DialogTitle>เพิ่มบริการ คิว <span class="num">{{ extendRow ? formatQueueNumber(extendRow.queue_number) : '' }}</span></DialogTitle>
          <DialogDescription v-if="extendRow?.queue_status === 'IN_SERVICE'">{{ extendRow.therapist?.nickname }} ให้บริการต่อทันทีเมื่อ {{ extendRow.service_name }} จบ</DialogDescription>
          <DialogDescription v-else>ต่อจาก {{ extendRow?.service_name }} · หมอคนเดียวกันทำต่อเมื่อรายการแรกจบ</DialogDescription>
        </DialogHeader>
        <form class="grid gap-4" @submit.prevent="submitExtend">
          <SelectField v-model="extendOption" label="บริการที่เพิ่ม" :items="extendItems" placeholder="เลือกบริการ" />
          <DialogFooter class="gap-2">
            <Button type="button" variant="outline" @click="extendDialog = false">ปิด</Button>
            <Button type="submit" :disabled="!extendOption || !extendRow || busy === extendRow.queue_id">เพิ่มบริการ</Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>

    <!-- ลงเวลา -->
    <Dialog v-model:open="clockDialog">
      <DialogContent class="sm:max-w-md">
        <template v-if="!clockWho">
          <DialogHeader>
            <DialogTitle>ลงเวลาเข้า/ออกงาน</DialogTitle>
            <DialogDescription>เลือกชื่อของคุณ แล้วกด PIN</DialogDescription>
          </DialogHeader>
          <div class="grid gap-2">
            <button
              v-for="a in clockList"
              :key="a.employee_id"
              type="button"
              :disabled="!!a.clock_out_at"
              class="flex items-center justify-between gap-3 rounded-lg border border-border bg-card px-4 py-3 text-left transition-colors hover:bg-muted focus-visible:ring-3 focus-visible:ring-ring/50 focus-visible:outline-none disabled:cursor-not-allowed disabled:opacity-50"
              @click="clockWho = a; clockError = null"
            >
              <span class="font-medium text-heading">{{ a.nickname }}</span>
              <span class="text-sm text-muted-foreground">
                {{ a.clock_out_at ? `ออกแล้ว ${bangkokTime(a.clock_out_at)}` : a.clock_in_at ? `เข้า ${bangkokTime(a.clock_in_at)} · แตะเพื่อลงเวลาออก` : 'แตะเพื่อลงเวลาเข้า' }}
              </span>
            </button>
          </div>
          <DialogFooter><Button variant="outline" @click="clockDialog = false">ปิด</Button></DialogFooter>
        </template>
        <template v-else>
          <DialogHeader class="items-center text-center">
            <DialogTitle>{{ clockWho.nickname }}</DialogTitle>
            <DialogDescription>ลงเวลา{{ clockWho.clock_in_at ? 'ออก' : 'เข้า' }}งาน · กด PIN ของคุณ</DialogDescription>
          </DialogHeader>
          <PinPad ref="clockPad" :loading="clockLoading" :error="clockError" @submit="submitClock" />
          <div class="flex justify-center"><Button variant="ghost" @click="clockWho = null">ย้อนกลับ</Button></div>
        </template>
      </DialogContent>
    </Dialog>

    <!-- หมอกด PIN -->
    <Dialog v-model:open="pinDialog">
      <DialogContent class="sm:max-w-sm">
        <DialogHeader class="items-center text-center">
          <DialogTitle>{{ pinRow?.therapist?.nickname }}</DialogTitle>
          <DialogDescription v-if="pinRow">{{ pinActionLabel[pinAction(pinRow)] }}คิว {{ formatQueueNumber(pinRow.queue_number) }} · กด PIN ของคุณ</DialogDescription>
        </DialogHeader>
        <PinPad v-if="pinRow?.therapist" ref="pinPad" :loading="pinLoading" :error="pinError" @submit="submitPin" />
        <div class="flex justify-center"><Button variant="ghost" @click="pinDialog = false">ยกเลิก</Button></div>
      </DialogContent>
    </Dialog>

    <!-- ยกเลิก -->
    <Dialog v-model:open="cancelDialog">
      <DialogContent class="sm:max-w-md">
        <DialogHeader>
          <DialogTitle>ยกเลิกคิว <span class="num">{{ cancelRow ? formatQueueNumber(cancelRow.queue_number) : '' }}</span></DialogTitle>
          <DialogDescription>
            {{ cancelRow?.service_name }}<template v-if="cancelRow?.queue_status === 'COMPLETED' || cancelRow?.queue_status === 'IN_SERVICE'"> · {{ cancelRow.queue_status === 'IN_SERVICE' ? 'กำลังนวด' : 'นวดเสร็จแล้ว' }}: ยกเลิกแล้วจะไม่เก็บเงินรายการนี้ และหมอไม่ได้ค่าแรง ย้อนกลับไม่ได้</template>
          </DialogDescription>
        </DialogHeader>
        <form class="grid gap-4" @submit.prevent="submitCancel">
          <DialogFooter class="gap-2">
            <Button type="button" variant="outline" @click="cancelDialog = false">ปิด</Button>
            <Button type="submit" variant="destructive" :disabled="!cancelRow || busy === cancelRow.queue_id">ยืนยันยกเลิก</Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  </div>
</template>
