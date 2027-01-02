<script setup lang="ts">
// ชำระเงินของ Order: ออก Invoice ให้อัตโนมัติ (ข้ามขั้นร่าง · หักมัดจำอัตโนมัติ) → รับเงิน (เงินสด / โอน+สลิป — QR รวมกับโอน)
//   + ทิปแยกรายหมอ (หลายคนในบิลเดียว) ผ่าน pos_record_payment_tips (migration 074)
// ยกเลิกบิล (Void ต้องมีเหตุผล) / คืนเงิน (OWNER) — ใบเสร็จเก็บในระบบเท่านั้น
import { ArrowLeft, Banknote, Check, CircleCheck, QrCode } from '@lucide/vue'
import {
  formatBaht,
  formatDuration,
  formatQueueNumber,
  newIdempotencyKey,
  paymentMethodLabels,
  reasonSchema,
  bangkokTime,
  type InvoiceView,
  type PosBoard,
  type PosOrder,
  type PosOrderItem,
  type SlipCheck,
} from '@ifeew/shared'

const route = useRoute()
const supabase = useSupabaseClient()
const { isOwner } = useAccess()
const { run } = useStepUp()
const { call, callForm } = useEdgeFunction()

const orderId = computed(() => String(route.params.orderId))
const invoice = ref<InvoiceView | null>(null)
const loading = ref(true)
const saving = ref(false)
const message = ref<{ type: 'success' | 'error' | 'info'; text: string } | null>(null)
const ok = (text: string) => (message.value = { type: 'success', text })
const fail = (e: unknown, fallback?: string) => (message.value = { type: 'error', text: errorText(e, fallback) })

async function load() {
  loading.value = true
  try {
    invoice.value = (await must(supabase.rpc('pos_create_invoice', { p_order_id: orderId.value }))) as unknown as InvoiceView
    // ข้ามขั้นร่าง: ออก Invoice ทันทีแล้วไปบันทึกรับเงิน
    if (invoice.value.status === 'DRAFT') {
      invoice.value = (await must(supabase.rpc('pos_issue_invoice', { p_invoice_id: invoice.value.invoice_id }))) as unknown as InvoiceView
    }
  } catch (e) {
    fail(e, 'สร้าง Invoice ไม่สำเร็จ')
  } finally {
    loading.value = false
  }
}
onMounted(load)

// Realtime: บิลนี้เปลี่ยนจากเครื่องอื่น (รับเงิน / ยกเลิกบิล / คืนเงิน) → แสดงยอดล่าสุด ไม่ให้รับเงินซ้ำ
// โหลดด้วย pos_invoice (อ่านอย่างเดียว) — pos_create_invoice จะสร้างบิลใหม่ถ้าบิลเดิมถูกยกเลิก
async function reloadFromOtherDevice() {
  if (!invoice.value || saving.value) return
  const before = invoice.value.status
  try {
    const fresh = (await must(supabase.rpc('pos_invoice', { p_invoice_id: invoice.value.invoice_id }))) as unknown as InvoiceView
    if (saving.value) return // เครื่องนี้กำลังบันทึกอยู่ ผลของมันจะอัปเดตเอง
    invoice.value = fresh
    if (fresh.status !== before && fresh.status === 'PAID') message.value = { type: 'info', text: 'บิลนี้รับเงินครบแล้วจากเครื่องอื่น' }
    else if (fresh.status !== before && fresh.status === 'VOID') message.value = { type: 'info', text: 'บิลนี้ถูกยกเลิกจากเครื่องอื่นแล้ว' }
  } catch {
    // เงียบไว้: Realtime เป็นตัวช่วย ไม่ใช่เส้นทางหลัก
  }
}
useRealtimeReload(
  'checkout',
  () => (invoice.value ? [{ table: 'invoices', filter: `id=eq.${invoice.value.invoice_id}` }] : null),
  reloadFromOtherDevice,
)

// ---------------------------------------------------------------------------
// รายละเอียดทั้งหมด (แตะรายการ) — อ่านอย่างเดียว: ข้อมูลคิวของออเดอร์ + เวลาของบิล
// ---------------------------------------------------------------------------
const detailDialog = ref(false)
const detailOrder = ref<PosOrder | null>(null)
const detailError = ref<string | null>(null)
const detailLoading = ref(false)

async function openDetail() {
  detailDialog.value = true
  detailLoading.value = true
  detailError.value = null
  detailOrder.value = null
  try {
    const info = await must(supabase.from('service_orders').select('branch_id, business_date').eq('id', orderId.value).single())
    const board = (await must(supabase.rpc('pos_board', { p_branch_id: info!.branch_id, p_date: info!.business_date }))) as unknown as PosBoard
    detailOrder.value = board.orders.find((o) => o.order_id === orderId.value) ?? null
    if (!detailOrder.value) detailError.value = 'ไม่พบข้อมูลคิวของบิลนี้'
  } catch (e) {
    detailError.value = errorText(e, 'โหลดรายละเอียดไม่สำเร็จ')
  } finally {
    detailLoading.value = false
  }
}

const dateTime = (iso: string | null) =>
  iso ? `${new Date(iso).toLocaleDateString('th-TH', { day: 'numeric', month: 'short', timeZone: 'Asia/Bangkok' })} ${bangkokTime(iso)} น.` : null
const filled = (fields: Array<[string, string | null | undefined]>) => fields.filter((f): f is [string, string] => !!f[1])

const queueFields = (q: PosOrderItem) => {
  const fuel = Number(q.therapist?.fuel_amount ?? 0)
  return filled([
    ['หมอ', q.therapist ? `${q.therapist.nickname}${q.therapist.is_freelance ? ' (หมอวิ่ง)' : ''}` : 'ยังไม่มีหมอ'],
    ['ค่าน้ำมันหมอวิ่ง', fuel > 0 ? formatBaht(fuel) : null],
    ['ราคา', formatBaht(Number(q.unit_price))],
    ['นัดเวลา', `${bangkokTime(q.planned_starts_at)}–${bangkokTime(q.planned_ends_at)} น.`],
    ['เริ่มนวด', dateTime(q.started_at)],
    ['นวดเสร็จ', dateTime(q.completed_at)],
    ['เปลี่ยนหมอ', q.handovers.map((h) => `${h.nickname} ${bangkokTime(h.started_at)}–${bangkokTime(h.ended_at)} (${h.reason})`).join(', ')],
    ['เหตุผลที่ยกเลิก', q.queue_status === 'CANCELLED' ? q.cancel_reason : null],
  ])
}

const billFields = computed(() => {
  const v = invoice.value
  const o = detailOrder.value
  if (!v) return []
  return filled([
    ['ลูกค้า', [v.customer_name ?? 'ลูกค้าทั่วไป', o?.phone_masked].filter(Boolean).join(' · ')],
    ['ช่องทาง', o ? (o.booking_code ? `จองล่วงหน้า ${o.booking_code}` : 'หน้าร้าน') : null],
    ['เปิดคิว', dateTime(o?.created_at ?? null)],
    ['หมายเหตุ', o?.note],
    ['เลขที่บิล', v.invoice_number],
    ['เลขที่ใบเสร็จ', v.receipt_number],
    ['ออกบิล', dateTime(v.issued_at)],
    ['จ่ายครบ', dateTime(v.paid_at)],
    ['ก่อนส่วนลด', formatBaht(Number(v.subtotal))],
    ['ส่วนลด', Number(v.discount_total) ? formatBaht(Number(v.discount_total)) : null],
    ['ยอดบิล', formatBaht(Number(v.total))],
    ['คืนเงินแล้ว', Number(v.refunded_amount) ? formatBaht(Number(v.refunded_amount)) : null],
  ])
})

// จ่ายครบแล้ว = หน้าเป็นใบเสร็จใบเดียว (สถานะ · รายการ · การรับเงิน อยู่ในการ์ดเดียวกัน)
const paid = computed(() => invoice.value?.status === 'PAID')
const isDraft = computed(() => invoice.value?.status === 'DRAFT')
const payable = computed(() => ['ISSUED', 'PARTIALLY_PAID'].includes(invoice.value?.status ?? ''))

// ---------------------------------------------------------------------------
// ส่วนลด (ร่างเท่านั้น)
// ---------------------------------------------------------------------------
const discountDialog = ref(false)
const discountItem = ref<InvoiceView['items'][number] | null>(null)
const discountAmount = ref<number | string>(0)
const discountReason = ref('')

function openDiscount(item: InvoiceView['items'][number]) {
  discountItem.value = item
  discountAmount.value = Number(item.discount_amount)
  discountReason.value = item.discount_reason ?? ''
  discountDialog.value = true
}

async function saveDiscount() {
  if (!discountItem.value) return
  const itemId = discountItem.value.invoice_item_id
  saving.value = true
  try {
    invoice.value = (await run(() => must(supabase.rpc('pos_set_invoice_discount', {
      p_invoice_item_id: itemId, p_amount: Number(discountAmount.value) || 0, p_reason: discountReason.value.trim() || null,
    })))) as unknown as InvoiceView
    discountDialog.value = false
  } catch (e) {
    fail(e)
  } finally {
    saving.value = false
  }
}

async function issue() {
  if (!invoice.value) return
  saving.value = true
  try {
    invoice.value = (await must(supabase.rpc('pos_issue_invoice', { p_invoice_id: invoice.value.invoice_id }))) as unknown as InvoiceView
    ok(`ออก Invoice ${invoice.value.invoice_number}`)
    resetPayment()
  } catch (e) {
    fail(e)
  } finally {
    saving.value = false
  }
}

// ---------------------------------------------------------------------------
// รับเงิน
// ---------------------------------------------------------------------------
// โอน = รวม QR หน้าร้าน + โอนเข้าบัญชี (บันทึกเป็น BANK_TRANSFER)
const method = ref<'CASH' | 'BANK_TRANSFER'>('CASH')
// รับเต็มยอดค้างเสมอ (ไม่มีช่องกรอกยอด/เงินทอน) · ทิปแยกรายหมอ บวกเพิ่มจากยอดบิล
const amount = computed(() => (invoice.value ? Number(invoice.value.balance) : 0))
// สลิปของการรับเงินครั้งนี้ แนบได้หลายรูป (ลูกค้าแบ่งโอน) — ผลตรวจล่าสุดถือรูปครบทุกใบ
type Slips = SlipCheck & { slip_paths?: string[] }
const MAX_SLIPS = 5
const slip = ref<Slips | null>(null)
const slipPaths = computed(() => (slip.value ? slip.value.slip_paths ?? [slip.value.slip_path] : []))
const slipUploading = ref(false)
let payKey = newIdempotencyKey()

// ทิป: หมอที่ทำงานในบิลนี้ แต่ละคนใส่ยอดของตัวเอง (ว่าง/0 = ไม่ได้ทิป)
// หมอประจำมี employee_id · หมอวิ่งมีแค่ชื่อ (freelance_name)
type TipTherapist = { employee_id: string | null; freelance_name: string | null; nickname: string; services: string | null }
const therapists = ref<TipTherapist[]>([])
const tipKey = (t: TipTherapist) => t.employee_id ?? `walk-${t.freelance_name}`
const tipInput = reactive<Record<string, string | number>>({})
// โหลดรายชื่อหมอไม่สำเร็จ = ไม่รู้ว่าจะใส่ทิปให้ใคร → แจ้งและกันไม่ให้รับเงิน (ไม่งั้นกล่องทิปหายเงียบ ๆ แล้วทิปไม่ถูกบันทึก)
const therapistsError = ref<string | null>(null)
async function loadTherapists() {
  if (!invoice.value) return
  try {
    therapists.value = (await must(supabase.rpc('pos_invoice_therapists', { p_invoice_id: invoice.value.invoice_id }))) as unknown as typeof therapists.value
    therapistsError.value = null
  } catch (e) {
    therapists.value = []
    therapistsError.value = errorText(e, 'โหลดรายชื่อหมอไม่สำเร็จ')
  }
}
watch(() => invoice.value?.invoice_id, loadTherapists)
const tips = computed(() =>
  therapists.value
    .map((t) => ({
      ...(t.employee_id ? { employee_id: t.employee_id } : { freelance_name: t.freelance_name! }),
      amount: Math.round((Number(tipInput[tipKey(t)]) || 0) * 100) / 100,
    }))
    .filter((t) => t.amount > 0),
)
const tipBad = computed(() => therapists.value.some((t) => Number(tipInput[tipKey(t)]) < 0))
const tipTotal = computed(() => tips.value.reduce((s, t) => s + t.amount, 0))
const grandTotal = computed(() => amount.value + tipTotal.value)

function resetPayment() {
  slip.value = null
  payKey = newIdempotencyKey()
  for (const k of Object.keys(tipInput)) delete tipInput[k]
}
watch(() => invoice.value?.invoice_id, resetPayment)
// เปลี่ยนวิธีจ่าย/ยอด/ทิป → สลิปเดิมยอดไม่ตรงแล้ว ต้องถ่ายใหม่
watch([method, amount, tipTotal], () => {
  slip.value = null
  payKey = newIdempotencyKey()
})

async function onSlipSelected(files: File[]) {
  if (!invoice.value) return
  const previous = slip.value
  if (slipPaths.value.length + files.length > MAX_SLIPS) {
    message.value = { type: 'error', text: `แนบสลิปได้สูงสุด ${MAX_SLIPS} รูป` }
    return
  }
  slipUploading.value = true
  try {
    const form = new FormData()
    for (const file of files) form.append('file', file)
    if (previous) form.append('previous_slip_check_id', previous.slip_check_id)
    form.append('invoice_id', invoice.value.invoice_id)
    form.append('amount', String(grandTotal.value))
    const total = grandTotal.value
    const check = await callForm<Slips>('pos-payment-slip', form)
    // ยอด/ทิปเปลี่ยนระหว่างอัปโหลด = สลิปชุดนี้ใช้ไม่ได้แล้ว
    if (total === grandTotal.value) slip.value = check
  } catch (err) {
    message.value = { type: 'error', text: edgeErrorText(err, 'อัปโหลดสลิปไม่สำเร็จ') }
  } finally {
    slipUploading.value = false
  }
}

const canPay = computed(() => {
  if (!payable.value || !(amount.value > 0) || tipBad.value || therapistsError.value) return false
  if (method.value === 'CASH') return true
  // โอน/QR: ต้องแนบสลิปก่อน (ไม่ตรวจสลิปอัตโนมัติ)
  return !!slip.value && slip.value.outcome !== 'REJECTED'
})

async function pay() {
  if (!invoice.value || !canPay.value) return
  saving.value = true
  try {
    invoice.value = (await must(supabase.rpc('pos_record_payment_tips', {
      p_invoice_id: invoice.value.invoice_id,
      p_method: method.value,
      p_amount: amount.value,
      p_slip_check_id: method.value === 'CASH' ? null : slip.value!.slip_check_id,
      p_manual_reason: null,
      p_tips: tips.value,
      p_idempotency_key: payKey,
    }))) as unknown as InvoiceView
    // จ่ายครบ: กล่องเขียว "จ่ายครบแล้ว" บอกอยู่แล้ว → ค้างไว้ 3 วินาทีแล้วกลับหน้าคิว
    if (invoice.value.status === 'PAID') startBackCountdown()
    else ok('บันทึกการรับเงินแล้ว')
    resetPayment()
  } catch (e) {
    fail(e)
  } finally {
    saving.value = false
  }
}

// หลังรับเงินครบ: นับถอยหลัง 3 วินาทีแล้วกลับหน้าคิว (เฉพาะตอนเพิ่งจ่าย ไม่ใช่ตอนเปิดดูบิลที่จ่ายแล้ว)
const backCountdown = ref(0)
let backTimer: ReturnType<typeof setInterval> | null = null
function stopBackCountdown() {
  if (backTimer) clearInterval(backTimer)
  backTimer = null
  backCountdown.value = 0
}
function startBackCountdown() {
  stopBackCountdown()
  backCountdown.value = 3
  backTimer = setInterval(() => {
    backCountdown.value--
    if (backCountdown.value <= 0) {
      stopBackCountdown()
      navigateTo('/queue')
    }
  }, 1000)
}
onBeforeUnmount(stopBackCountdown)

// สลิปอยู่บน Cloudinary (private) หรือ bucket เดิม — ขอ URL ที่เซ็นแล้วจาก Edge Function (ตรวจสิทธิ์สาขา)
const slipUrl = async (path: string) => (await call<{ url: string }>('payment-slip-url', { slip_path: path })).url

// รูปสลิปของการรับเงินแต่ละรายการ แสดงในใบเสร็จเลย
const paymentSlips = ref<Record<string, string[]>>({})
const slipImages = ref<Record<string, string>>({})
watch(() => (invoice.value?.payments ?? []).flatMap((p) => (p.slip_path ? [p.payment_id] : [])).join(), async () => {
  paymentSlips.value = await fetchPaymentSlips(supabase, invoice.value?.payments ?? [])
  for (const path of Object.values(paymentSlips.value).flat()) {
    if (slipImages.value[path]) continue
    try {
      slipImages.value = { ...slipImages.value, [path]: await slipUrl(path) }
    } catch {
      // ไม่มีรูปย่อก็ยังกด “ดูสลิป” ได้ (ปุ่มนั้นแจ้งข้อผิดพลาดเอง)
    }
  }
})

// รูปเต็มเปิดในหน้าเดิม (ซูมได้) ไม่เปิดแท็บใหม่
const viewing = ref<{ url: string | null; failed: boolean } | null>(null)
async function viewSlip(path: string) {
  viewing.value = { url: null, failed: false }
  try {
    const url = await slipUrl(path)
    if (viewing.value) viewing.value = { url, failed: false }
  } catch (err) {
    viewing.value = null
    message.value = { type: 'error', text: edgeErrorText(err, 'เปิดสลิปไม่สำเร็จ') }
  }
}

// ---------------------------------------------------------------------------
// Void / คืนเงิน
// ---------------------------------------------------------------------------
const voidDialog = ref(false)
const voidReason = ref('')
let voidKey = newIdempotencyKey()

async function submitVoid() {
  if (!invoice.value || !reasonSchema.safeParse(voidReason.value).success) {
    fail(null, 'กรุณาระบุเหตุผล')
    return
  }
  const id = invoice.value.invoice_id
  saving.value = true
  try {
    invoice.value = (await run(() => must(supabase.rpc('pos_void_invoice', {
      p_invoice_id: id, p_reason: voidReason.value.trim(), p_idempotency_key: voidKey,
    })))) as unknown as InvoiceView
    voidDialog.value = false
    // ทุกคิวจบแล้ว → ระบบยกเลิกรายการกลุ่มนี้ด้วย (หายจากคิวที่รอชำระ) → กลับหน้าคิว
    const { data: order } = await supabase.from('service_orders').select('status').eq('id', orderId.value).maybeSingle()
    if (order?.status === 'CANCELLED') {
      ok('ยกเลิกบิลและรายการนี้แล้ว')
      await navigateTo('/queue')
      return
    }
    ok('ยกเลิกบิลแล้ว ยังมีคิวที่ยังไม่เสร็จ ออกบิลใหม่ได้ด้วยปุ่ม “ออกบิลใหม่”')
  } catch (e) {
    fail(e)
  } finally {
    saving.value = false
    voidKey = newIdempotencyKey()
  }
}

const refundDialog = ref(false)
const refundPayment = ref<InvoiceView['payments'][number] | null>(null)
const refundForm = reactive({ amount: '' as number | string, method: 'CASH' as 'CASH' | 'BANK_TRANSFER', reference: '', reason: '' })
let refundKey = newIdempotencyKey()

function openRefund(p: InvoiceView['payments'][number]) {
  refundPayment.value = p
  Object.assign(refundForm, { amount: Number(p.amount) - Number(p.refunded), method: 'CASH', reference: '', reason: '' })
  refundKey = newIdempotencyKey()
  refundDialog.value = true
}

async function submitRefund() {
  if (!refundPayment.value) return
  const paymentId = refundPayment.value.payment_id
  saving.value = true
  try {
    invoice.value = (await run(() => must(supabase.rpc('pos_refund_payment', {
      p_payment_id: paymentId, p_amount: Number(refundForm.amount), p_method: refundForm.method,
      p_reference: refundForm.reference.trim() || null, p_reason: refundForm.reason.trim(), p_idempotency_key: refundKey,
    })))) as unknown as InvoiceView
    refundDialog.value = false
    ok('บันทึกการคืนเงินแล้ว')
  } catch (e) {
    fail(e)
  } finally {
    saving.value = false
  }
}
</script>

<template>
  <!-- ทางเดียวจากบนลงล่าง: ยอดที่ต้องจ่าย → รายการ → วิธีจ่าย → ปุ่มยืนยัน · ประวัติการรับเงิน/ยกเลิกบิลอยู่ท้ายหน้า -->
  <div class="mx-auto grid max-w-2xl gap-5">
    <div class="flex items-center gap-2">
      <Button as-child variant="ghost" size="icon" aria-label="กลับหน้าคิว"><NuxtLink to="/queue"><ArrowLeft class="size-5" /></NuxtLink></Button>
      <h1 class="m-0 min-w-0 flex-1 truncate text-lg font-semibold">{{ invoice?.customer_name ?? 'ลูกค้าทั่วไป' }}</h1>
    </div>

    <MessageAlert :message="message" @close="message = null" />
    <LoadingBar v-if="loading" />

    <template v-if="invoice">
      <div :class="paid ? 'overflow-hidden rounded-xl border border-border bg-card shadow-soft' : 'grid gap-5'">
      <!-- สถานะ / ยอด -->
      <div v-if="paid" class="grid justify-items-center gap-1 bg-success-soft px-5 py-6 text-center text-success-ink">
        <span class="mb-1 grid size-12 place-items-center rounded-full bg-card" aria-hidden="true"><Check class="size-6" /></span>
        <p class="m-0 text-[15px] font-semibold">จ่ายครบแล้ว</p>
        <p class="num m-0 text-4xl leading-tight font-semibold">{{ formatBaht(Number(invoice.total)) }}</p>
        <p v-if="invoice.receipt_number" class="m-0 text-[13px]">ใบเสร็จ <span class="num">{{ invoice.receipt_number }}</span></p>
        <p v-if="backCountdown > 0" class="m-0 mt-2 text-sm">
          กลับหน้าคิวใน <span class="num font-semibold">{{ backCountdown }}</span> วินาที…
          <button type="button" class="ml-1 font-medium underline underline-offset-2" @click="stopBackCountdown">อยู่หน้านี้ต่อ</button>
        </p>
      </div>
      <div v-else-if="invoice.status === 'VOID'" class="grid gap-3 rounded-xl bg-danger-soft px-5 py-4 text-danger-ink">
        <p class="m-0 text-lg font-semibold">บิลนี้ถูกยกเลิกแล้ว</p>
        <p v-if="invoice.void_reason" class="m-0 text-[15px]">เหตุผล: {{ invoice.void_reason }}</p>
        <Button class="w-fit" @click="load">ออกบิลใหม่</Button>
      </div>
      <div v-else class="rounded-xl border border-border bg-card px-5 py-4 shadow-soft">
        <p class="m-0 text-[15px] text-muted-foreground">ยอดที่ต้องจ่าย</p>
        <p class="num m-0 text-4xl leading-tight font-semibold text-heading">{{ formatBaht(Number(invoice.balance)) }}</p>
        <p v-if="Number(invoice.paid_amount) > 0" class="m-0 text-sm text-muted-foreground">
          จ่ายไปแล้ว <span class="num">{{ formatBaht(Number(invoice.paid_amount)) }}</span> จากทั้งหมด <span class="num">{{ formatBaht(Number(invoice.total)) }}</span>
        </p>
      </div>

      <!-- รายการ -->
      <section :class="paid ? '' : 'rounded-xl border border-border bg-card shadow-soft'" aria-labelledby="items-h">
        <div class="flex items-center justify-between gap-3 py-1.5 pr-3 pl-5" :class="paid ? 'pt-3' : 'border-b border-border'">
          <h2 id="items-h" class="m-0 text-[15px] font-semibold">รายการ</h2>
          <Button size="sm" variant="ghost" @click="openDetail">ดูรายละเอียด</Button>
        </div>
        <ul class="m-0 grid list-none p-0">
          <li v-for="i in invoice.items" :key="i.invoice_item_id" class="flex items-start justify-between gap-3 px-5 py-2.5" :class="paid ? '' : 'border-b border-border last:border-0'">
            <div
              role="button"
              tabindex="0"
              class="min-w-0 flex-1 cursor-pointer rounded-md focus-visible:ring-3 focus-visible:ring-ring/50 focus-visible:outline-none"
              @click="openDetail"
              @keydown.enter.prevent="openDetail"
              @keydown.space.prevent="openDetail"
            >
              <p class="m-0 text-[15px] text-heading">{{ i.description }} <span class="text-muted-foreground">{{ formatDuration(i.duration_minutes) }}</span></p>
              <p v-if="Number(i.discount_amount)" class="m-0 text-sm text-muted-foreground">
                ลด <span class="num">{{ formatBaht(Number(i.discount_amount)) }}</span><template v-if="i.discount_reason"> · {{ i.discount_reason }}</template>
              </p>
            </div>
            <div class="flex shrink-0 items-center gap-2">
              <span class="num text-[15px] font-medium text-heading">{{ formatBaht(Number(i.line_total)) }}</span>
              <Button v-if="isDraft" size="sm" variant="ghost" @click="openDiscount(i)">ส่วนลด</Button>
            </div>
          </li>
        </ul>
        <p class="m-0 flex items-baseline justify-between border-t px-5 py-3" :class="paid ? 'mx-0 border-dashed border-input' : 'border-border'">
          <span class="text-[15px] font-semibold text-heading">รวม</span>
          <span class="num text-lg font-semibold text-heading">{{ formatBaht(Number(invoice.total)) }}</span>
        </p>
        <div v-if="isDraft" class="flex flex-wrap items-center justify-end gap-3 border-t border-border px-5 py-3">
          <span v-if="invoice.deposit_available" class="text-sm text-muted-foreground">หักมัดจำ <span class="num">{{ formatBaht(Number(invoice.deposit_available)) }}</span> ให้อัตโนมัติ</span>
          <Button :disabled="saving" @click="issue">ยืนยันรายการ</Button>
        </div>
      </section>

      <!-- รับเงิน -->
      <section v-if="payable" class="grid gap-4 rounded-xl border-2 border-primary/30 bg-card p-5 shadow-soft" aria-labelledby="pay-h">
        <h2 id="pay-h" class="m-0 text-[15px] font-semibold">ลูกค้าจ่ายด้วยอะไร</h2>
        <div class="grid grid-cols-2 gap-2" role="radiogroup" aria-label="วิธีรับเงิน">
          <button
            v-for="m in ([{ value: 'CASH', label: 'เงินสด', icon: Banknote }, { value: 'BANK_TRANSFER', label: 'โอน / สแกน QR', icon: QrCode }] as const)"
            :key="m.value"
            type="button"
            role="radio"
            :aria-checked="method === m.value"
            class="flex h-14 items-center justify-center gap-2 rounded-lg border-2 text-[15px] font-medium transition-colors focus-visible:ring-3 focus-visible:ring-ring/50 focus-visible:outline-none"
            :class="method === m.value ? 'border-primary bg-secondary text-heading' : 'border-border text-muted-foreground hover:border-input hover:text-heading'"
            @click="method = m.value"
          >
            <component :is="m.icon" class="size-5" /> {{ m.label }}
          </button>
        </div>

        <Alert v-if="therapistsError" variant="destructive">
          <AlertDescription class="flex flex-wrap items-center justify-between gap-2">
            <span>{{ therapistsError }} — ยังรับเงินไม่ได้ เพราะใส่ทิปไม่ได้</span>
            <Button type="button" size="sm" variant="outline" @click="loadTherapists">ลองใหม่</Button>
          </AlertDescription>
        </Alert>

        <!-- ทิป: แยกรายหมอ (ให้หลายคนในบิลเดียวได้) -->
        <fieldset v-if="therapists.length" class="m-0 grid gap-2 rounded-lg border border-border p-3">
          <legend class="px-1 text-[15px] font-semibold">ทิป <span class="font-normal text-muted-foreground">(ถ้ามี · ใส่เฉพาะคนที่ได้)</span></legend>
          <div v-for="t in therapists" :key="tipKey(t)" class="grid grid-cols-[minmax(0,1fr)_8.5rem] items-center gap-3">
            <label :for="`tip-${tipKey(t)}`" class="min-w-0">
              <span class="block truncate text-[15px] font-medium text-heading">{{ t.nickname }}<span v-if="!t.employee_id" class="ml-1.5 text-xs font-normal text-brand-accent">หมอวิ่ง</span></span>
              <span v-if="t.services" class="block truncate text-xs text-muted-foreground">{{ t.services }}</span>
            </label>
            <TextField
              :id="`tip-${tipKey(t)}`"
              v-model="tipInput[tipKey(t)]"
              inputmode="decimal"
              placeholder="0"
              suffix="บาท"
              :aria-label="`ทิปของ ${t.nickname}`"
            />
          </div>
          <p v-if="tipTotal > 0" class="m-0 flex justify-between border-t border-border pt-2 text-sm">
            <span class="text-muted-foreground">รวมทิป</span><span class="num font-semibold text-heading">{{ formatBaht(tipTotal) }}</span>
          </p>
          <p v-if="tipBad" class="m-0 text-sm text-danger-ink">ยอดทิปต้องไม่ติดลบ</p>
        </fieldset>

        <p v-if="method === 'CASH'" class="m-0 text-[15px] text-muted-foreground">
          รับเงินสด <span class="num font-semibold text-heading">{{ formatBaht(grandTotal) }}</span> จากลูกค้า<template v-if="tipTotal > 0"> (ค่าบริการ <span class="num">{{ formatBaht(amount) }}</span> + ทิป <span class="num">{{ formatBaht(tipTotal) }}</span>)</template> แล้วกดปุ่มด้านล่าง
        </p>
        <div v-else class="grid gap-3">
          <p class="m-0 text-[15px] text-muted-foreground">
            ให้ลูกค้าโอน <span class="num font-semibold text-heading">{{ formatBaht(grandTotal) }}</span><template v-if="tipTotal > 0"> (รวมทิป <span class="num">{{ formatBaht(tipTotal) }}</span>)</template> แล้วแนบรูปสลิป
          </p>
          <template v-if="slip">
            <div class="grid gap-1 rounded-lg bg-success-soft px-4 py-2 text-[15px] text-success-ink">
              <div v-for="(path, n) in slipPaths" :key="path" class="flex items-center justify-between gap-3 py-1">
                <span class="flex items-center gap-2"><CircleCheck class="size-5" /> แนบสลิปแล้ว<template v-if="slipPaths.length > 1"> · ใบที่ {{ n + 1 }}</template></span>
                <Button type="button" size="sm" variant="ghost" @click="viewSlip(path)">ดู</Button>
              </div>
            </div>
            <div class="flex items-center justify-between gap-3">
              <p class="m-0 text-sm text-muted-foreground">{{ slipPaths.length < MAX_SLIPS ? 'มีสลิปอีกใบ แนบเพิ่มได้' : `ครบ ${MAX_SLIPS} รูปแล้ว` }}</p>
              <Button type="button" size="sm" variant="ghost" :disabled="slipUploading" @click="slip = null">ลบแล้วแนบใหม่</Button>
            </div>
          </template>
          <ImagePicker v-if="slipPaths.length < MAX_SLIPS" multiple :disabled="slipUploading || !(amount > 0)" @change="onSlipSelected" />
          <p v-if="slipUploading" class="m-0 text-sm text-muted-foreground">กำลังอัปโหลด…</p>
        </div>

        <Button size="lg" class="h-12 w-full text-base" :disabled="!canPay || saving" @click="pay">
          <Check /> {{ saving ? 'กำลังบันทึก…' : `ได้รับเงินแล้ว ${formatBaht(grandTotal)}${tipTotal > 0 ? ' (รวมทิป)' : ''}` }}
        </Button>
      </section>

      <!-- ประวัติการรับเงิน -->
      <section v-if="invoice.payments.length || invoice.tips.length" :class="paid ? 'border-t border-dashed border-input pb-1' : 'rounded-xl border border-border bg-card'" aria-labelledby="hist-h">
        <h2 id="hist-h" class="m-0 px-5 pt-3 pb-1 text-[15px] font-semibold">รับเงินแล้ว</h2>
        <ul class="m-0 grid list-none p-0">
          <li v-for="p in invoice.payments" :key="p.payment_id" class="flex flex-wrap items-center gap-x-3 gap-y-2 px-5 py-2.5">
            <span class="grid size-9 shrink-0 place-items-center rounded-full bg-secondary text-primary" aria-hidden="true">
              <component :is="p.method === 'CASH' || p.method === 'DEPOSIT' ? Banknote : QrCode" class="size-4" />
            </span>
            <div class="min-w-0 flex-1" :class="{ 'text-muted-foreground line-through': p.status === 'VOID' }">
              <span class="text-[15px] text-heading">{{ paymentMethodLabels[p.method] }}</span> <span class="num font-semibold text-heading">{{ formatBaht(Number(p.amount)) }}</span>
              <span class="block text-[13px] text-muted-foreground">
                <span class="num">{{ bangkokTime(p.received_at) }}</span> {{ p.received_by_name ?? '' }}
                <template v-if="Number(p.refunded)"> · คืนแล้ว <span class="num">{{ formatBaht(Number(p.refunded)) }}</span></template>
              </span>
            </div>
            <div class="flex gap-1">
              <Button v-if="p.slip_path && (paymentSlips[p.payment_id]?.length ?? 1) === 1" size="sm" variant="outline" @click="viewSlip(p.slip_path)">ดูสลิป</Button>
              <Button v-if="isOwner && p.status === 'SUCCESS' && p.method !== 'DEPOSIT' && Number(p.refunded) < Number(p.amount)"
                size="sm" variant="ghost" class="text-danger-ink" @click="openRefund(p)">คืนเงิน</Button>
            </div>
            <template v-for="(path, n) in paymentSlips[p.payment_id] ?? []" :key="path">
              <button
                v-if="slipImages[path]"
                type="button"
                class="w-full overflow-hidden rounded-lg border border-border bg-muted focus-visible:ring-3 focus-visible:ring-ring/60 focus-visible:outline-none"
                :aria-label="`ดูรูปสลิปเต็ม ใบที่ ${n + 1}`"
                @click="viewSlip(path)"
              >
                <img :src="slipImages[path]" :alt="`สลิปโอนเงิน ใบที่ ${n + 1}`" class="h-72 w-full object-contain">
              </button>
            </template>
          </li>
        </ul>
        <div v-if="invoice.tips.length" class="mx-5 border-t border-border py-2.5 text-sm">
          <p v-for="t in invoice.tips" :key="t.tip_id" class="m-0" :class="{ 'line-through': t.status === 'VOID' }">
            ทิป {{ t.nickname }} <span class="num">{{ formatBaht(Number(t.amount)) }}</span> ({{ paymentMethodLabels[t.method as 'CASH'] }}){{ t.status === 'PAID_OUT' ? ' · จ่ายหมอแล้ว' : '' }}
          </p>
        </div>
      </section>
      </div>

      <div v-if="invoice.status !== 'VOID'" class="flex justify-center">
        <Button variant="ghost" size="sm" class="text-danger-ink hover:bg-danger-soft hover:text-danger-ink" @click="voidDialog = true; voidReason = ''">ยกเลิกบิลนี้</Button>
      </div>
    </template>

    <ImageViewer
      v-if="viewing"
      open
      title="สลิปโอนเงิน"
      :note="invoice?.invoice_number ?? undefined"
      :url="viewing.url"
      :failed="viewing.failed"
      @close="viewing = null"
    />

    <!-- รายละเอียดทั้งหมด -->
    <Dialog v-model:open="detailDialog">
      <DialogContent class="max-h-[90dvh] grid-rows-[auto_minmax(0,1fr)_auto] sm:max-w-md">
        <DialogHeader>
          <DialogTitle>รายละเอียด</DialogTitle>
          <DialogDescription>ข้อมูลการนวดและบิลนี้</DialogDescription>
        </DialogHeader>
        <div class="-mx-6 grid grid-cols-1 content-start gap-4 overflow-y-auto px-6">
          <LoadingBar v-if="detailLoading" />
          <Alert v-if="detailError" variant="destructive"><AlertDescription>{{ detailError }}</AlertDescription></Alert>
          <section v-for="q in detailOrder?.items ?? []" :key="q.queue_id" class="grid gap-2 border-b border-border pb-4">
            <h3 class="m-0 text-[15px] font-semibold text-heading">
              คิว <span class="num">{{ formatQueueNumber(q.queue_number) }}</span> · {{ q.service_name }} {{ formatDuration(q.duration_minutes) }}
            </h3>
            <dl class="m-0 grid grid-cols-[auto_minmax(0,1fr)] gap-x-4 gap-y-1.5 text-[15px]">
              <template v-for="[label, value] in queueFields(q)" :key="label">
                <dt class="text-muted-foreground">{{ label }}</dt>
                <dd class="m-0 text-right font-medium break-words text-heading">{{ value }}</dd>
              </template>
            </dl>
          </section>
          <dl class="m-0 grid grid-cols-[auto_minmax(0,1fr)] gap-x-4 gap-y-1.5 text-[15px]">
            <template v-for="[label, value] in billFields" :key="label">
              <dt class="text-muted-foreground">{{ label }}</dt>
              <dd class="m-0 text-right font-medium break-words text-heading">{{ value }}</dd>
            </template>
          </dl>
        </div>
        <DialogFooter><Button variant="outline" @click="detailDialog = false">ปิด</Button></DialogFooter>
      </DialogContent>
    </Dialog>

    <!-- ส่วนลด -->
    <Dialog v-model:open="discountDialog">
      <DialogContent class="sm:max-w-md">
        <DialogHeader>
          <DialogTitle>ส่วนลด · {{ discountItem?.description }}</DialogTitle>
          <DialogDescription v-if="discountItem && invoice">
            ราคา {{ formatBaht(Number(discountItem.unit_price)) }} · พนักงานลดได้ไม่เกิน {{ invoice.max_staff_discount_percent }}% (เกินนี้ต้องให้เจ้าของร้านยืนยันตัวตน)
          </DialogDescription>
        </DialogHeader>
        <form class="grid gap-4" @submit.prevent="saveDiscount">
          <TextField v-model="discountAmount" type="number" label="ส่วนลด" suffix="บาท" class="num" />
          <TextField v-model="discountReason" label="เหตุผล" />
          <DialogFooter class="gap-2">
            <Button type="button" variant="outline" @click="discountDialog = false">ปิด</Button>
            <Button type="submit" :disabled="saving">บันทึก</Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>

    <!-- ยกเลิกบิล -->
    <Dialog v-model:open="voidDialog">
      <DialogContent class="sm:max-w-md">
        <DialogHeader>
          <DialogTitle>ยกเลิกบิล</DialogTitle>
          <DialogDescription>รายการลูกค้ากลุ่มนี้จะถูกยกเลิกและหายจาก “ยังไม่จ่าย” (ไม่เก็บเงิน · ไม่คิดค่าแรง) · ถ้ารับเงินแล้ว ต้องให้เจ้าของร้านยืนยันตัวตน</DialogDescription>
        </DialogHeader>
        <TextareaField v-model="voidReason" label="เหตุผล" hint="บังคับ" rows="2" />
        <DialogFooter class="gap-2">
          <Button variant="outline" @click="voidDialog = false">ปิด</Button>
          <Button variant="destructive" :disabled="saving" @click="submitVoid">ยืนยันยกเลิกบิล</Button>
        </DialogFooter>
      </DialogContent>
    </Dialog>

    <!-- คืนเงิน (OWNER) -->
    <Dialog v-model:open="refundDialog">
      <DialogContent class="sm:max-w-md">
        <DialogHeader>
          <DialogTitle>คืนเงิน</DialogTitle>
          <DialogDescription v-if="refundPayment">{{ paymentMethodLabels[refundPayment.method] }} {{ formatBaht(Number(refundPayment.amount)) }}</DialogDescription>
        </DialogHeader>
        <form class="grid gap-4" @submit.prevent="submitRefund">
          <TextField v-model="refundForm.amount" type="number" label="ยอดคืน" suffix="บาท" class="num" />
          <SegmentedControl v-model="refundForm.method" :items="[{ value: 'CASH', label: 'คืนเงินสด' }, { value: 'BANK_TRANSFER', label: 'โอนคืน' }]" label="วิธีคืนเงิน" />
          <TextField v-if="refundForm.method === 'BANK_TRANSFER'" v-model="refundForm.reference" label="เลขอ้างอิงการโอนคืน" />
          <TextareaField v-model="refundForm.reason" label="เหตุผล" hint="บังคับ" rows="2" />
          <DialogFooter class="gap-2">
            <Button type="button" variant="outline" @click="refundDialog = false">ปิด</Button>
            <Button type="submit" variant="destructive" :disabled="saving">คืนเงิน</Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  </div>
</template>
