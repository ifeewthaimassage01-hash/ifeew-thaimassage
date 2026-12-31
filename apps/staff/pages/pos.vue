<script setup lang="ts">
// หน้าร้าน (POS) — ออกแบบให้คนที่ไม่ถนัดเทคโนโลยีเข้าใจได้ทันที:
//   หน้าหลักมี 2 ทางเลือกชัด ๆ (รับลูกค้าใหม่ / ลูกค้าที่จองไว้) + รายชื่อลูกค้าวันนี้ (แต่ละคนมีปุ่มหลักปุ่มเดียว)
//   รับลูกค้า = ทำทีละขั้น: 1) ใครมา → 2) เลือกบริการ (การ์ด ไม่ใช่ dropdown) → 3) เลือกเวลา + ยืนยัน → เลขคิว
// กะเปิดอัตโนมัติ (migration 031) · ร้านไม่มีเครื่องพิมพ์: แจ้งเลขคิวที่แสดงบนจอแก่ลูกค้า
import { ArrowLeft, CalendarCheck, Check, ChevronDown, ChevronRight, Clock, Plus, UserPlus, X } from '@lucide/vue'
import {
  bangkokTime,
  formatBaht,
  formatDuration,
  formatQueueNumber,
  newIdempotencyKey,
  type PosStartSlot,
  type Database,
  type PosOrder,
  type StaffBookingRow,
  type StaffDashboard,
} from '@ifeew/shared'

type CatalogRow = Database['public']['Views']['v_public_branch_services']['Row']

const supabase = useSupabaseClient()
const { activeBranch, company } = useAccess()
const { board, loading, error, load } = usePosBoard()

const message = ref<{ type: 'success' | 'error' | 'info' | 'warning'; text: string } | null>(null)
const saving = ref(false)
const fail = (e: unknown, fallback?: string) => (message.value = { type: 'error', text: errorText(e, fallback) })

// หน้าจอ: home · bookings (รอเช็กอิน) · walkin (ทีละขั้น) · done (เลขคิว)
const screen = ref<'home' | 'bookings' | 'walkin' | 'done'>('home')
function show(s: typeof screen.value) {
  screen.value = s
  message.value = null
  window.scrollTo({ top: 0 })
  if (s === 'done') startCountdown()
  else stopCountdown()
}

// หน้าเลขคิว: แสดง 3 วินาทีแล้วไปหน้าคิวเอง (ไฮไลต์คิวใหม่) — กด "รับลูกค้าคนต่อไป" เพื่อยกเลิกการไป
const countdown = ref(0)
let countdownTimer: ReturnType<typeof setInterval> | null = null
function stopCountdown() {
  if (countdownTimer) clearInterval(countdownTimer)
  countdownTimer = null
  countdown.value = 0
}
function startCountdown() {
  stopCountdown()
  countdown.value = 3
  countdownTimer = setInterval(() => {
    countdown.value--
    if (countdown.value <= 0) goToQueue()
  }, 1000)
}
async function goToQueue() {
  const ids = newQueues.value.map((i) => i.queue_id)
  stopCountdown()
  await navigateTo({ path: '/queue', query: ids.length ? { new: ids.join(',') } : undefined })
}
onBeforeUnmount(stopCountdown)

// ---------------------------------------------------------------------------
// หน้าร้านไม่มีเรื่องเงินและไม่แสดงรายการคิว (ดูคิว/เก็บเงินที่หน้าคิว)
// ---------------------------------------------------------------------------
// เตียงและอุปกรณ์ตอนนี้ (ข้อมูลเดียวกับแดชบอร์ด) — โหลดใหม่เมื่อกระดานคิวเปลี่ยน (realtime) และทุก 30 วินาที
//   (เตียงที่จองล่วงหน้าเริ่ม "ใช้อยู่" เองเมื่อถึงเวลา โดยไม่มีอะไรเปลี่ยนใน DB)
const resources = ref<StaffDashboard['resources'] | null>(null)
async function loadResources() {
  if (!activeBranch.value) return
  const { data } = await supabase.rpc('staff_dashboard', { p_branch_id: activeBranch.value.branch_id })
  if (data) resources.value = (data as unknown as StaffDashboard).resources
}
watch(() => [board.value, activeBranch.value?.branch_id], loadResources, { immediate: true })
useLiveInterval(loadResources, 30_000)

// ---------------------------------------------------------------------------
// การจองวันนี้ที่รอเช็กอิน
// ---------------------------------------------------------------------------
const bookings = ref<StaffBookingRow[]>([])
const awaiting = computed(() => bookings.value.filter((b) => b.status === 'CONFIRMED'))
// โหลดพลาด ≠ ไม่มีข้อมูล: ต้องบอกให้รู้และให้ลองใหม่
const bookingsFailed = ref(false)
const catalogState = ref<'loading' | 'ready' | 'failed'>('ready')
const startsFailed = ref(false)

async function loadBookings() {
  if (!activeBranch.value || !board.value) return
  try {
    bookings.value = (await must(supabase.rpc('staff_bookings', {
      p_branch_id: activeBranch.value.branch_id, p_date: board.value.business_date,
    }))) as unknown as StaffBookingRow[]
    bookingsFailed.value = false
  } catch {
    bookings.value = []
    bookingsFailed.value = true
  }
}
watch(() => [board.value?.business_date, board.value?.orders.length], loadBookings)

// คิวที่เพิ่งสร้าง (แสดงเลขคิวให้แจ้งลูกค้า)
const created = ref<PosOrder | null>(null)
const createdBefore = ref<Set<string>>(new Set())
const newQueues = computed(() =>
  (created.value?.items ?? []).filter((i) => !createdBefore.value.has(i.queue_id) && i.queue_status !== 'CANCELLED'),
)

// กด "เช็กอิน" → ขั้น "เลือกหมอ" ก่อน (เหมือนรับลูกค้าหน้าร้าน) · ยังไม่บันทึกอะไร
//   กดยืนยันด้านล่าง = เช็กอินจริง (สร้างคิว) แล้วเริ่มนวดคิวที่เลือกหมอไว้
//   ย้อนกลับ = ไม่เกิดอะไรขึ้น การจองยังรอเช็กอินอยู่
const checkinBooking = ref<StaffBookingRow | null>(null)
const checkinMode = computed(() => !!checkinBooking.value)

async function checkIn(b: StaffBookingRow) {
  if (!therapists.value.length) {
    // สาขาไม่มีหมอในระบบ: เช็กอินเลยเหมือนเดิม
    checkinBooking.value = b
    assigns.value = b.items.map(() => ({ kind: 'none', employeeId: null, name: '', fuel: false }))
    await finishCheckin()
    return
  }
  addToOrder.value = null
  customerLabel.value = b.customer_name
  checkinBooking.value = b
  assigns.value = b.items.map(() => ({ kind: 'none', employeeId: null, name: '', fuel: false }))
  step.value = 4
  show('walkin')
  await loadFuelSetting()
}

// ---------------------------------------------------------------------------
// รับลูกค้า / เพิ่มบริการ — ทีละขั้น
// ---------------------------------------------------------------------------
const addToOrder = ref<PosOrder | null>(null) // != null = เพิ่มบริการให้ลูกค้าเดิม (ข้ามขั้นเลือกลูกค้า)
const step = ref<1 | 2 | 3 | 4>(1)
const customerLabel = ref('ลูกค้าทั่วไป')
const catalog = ref<CatalogRow[]>([])
const picked = ref<string[]>([]) // option_id ต่อคน (คนละ 1 รายการ)
const starts = ref<PosStartSlot[]>([])
const startAt = ref<string | null>(null)
const startsLoading = ref(false)

// เวลาเริ่ม = dropdown ชั่วโมง + นาที (ทุก 5 นาที) ช่วงที่เต็มติดป้าย "เต็ม" และกดไปต่อไม่ได้
const slotParts = (s: PosStartSlot) => ({ h: s.time.slice(0, 2), m: s.time.slice(3, 5) })
const currentSlot = computed(() => starts.value.find((x) => x.starts_at === startAt.value) ?? null)
const currentParts = computed(() => (currentSlot.value ? slotParts(currentSlot.value) : null))
const slotFull = computed(() => currentSlot.value?.full === true)
const hourItems = computed(() => {
  const hours = [...new Set(starts.value.map((s) => slotParts(s).h))]
  return hours.map((h) => {
    const allFull = starts.value.filter((s) => slotParts(s).h === h).every((s) => s.full)
    return { title: `${h} น.${allFull ? ' · เต็ม' : ''}`, value: h }
  })
})
const minuteItems = computed(() =>
  starts.value
    .filter((s) => slotParts(s).h === currentParts.value?.h)
    .map((s) => ({ title: `${slotParts(s).m} นาที${s.full ? ' · เต็ม' : ''}`, value: slotParts(s).m })),
)
const startHour = computed({
  get: () => currentParts.value?.h,
  set: (h?: string) => {
    const inHour = starts.value.filter((s) => slotParts(s).h === h)
    // คงนาทีเดิมถ้าชั่วโมงใหม่มี ไม่งั้นใช้ช่วงว่างแรกของชั่วโมงนั้น
    const keep = inHour.find((s) => slotParts(s).m === currentParts.value?.m)
    startAt.value = (keep ?? inHour.find((s) => !s.full) ?? inHour[0])?.starts_at ?? startAt.value
  },
})
const startMinute = computed({
  get: () => currentParts.value?.m,
  set: (m?: string) => {
    const hit = starts.value.find((s) => slotParts(s).h === currentParts.value?.h && slotParts(s).m === m)
    if (hit) startAt.value = hit.starts_at
  },
})
// ข้อความบนการ์ด: "เตียงเต็ม 5/5" หรือ "เตียงไม่พอ 3/5 (ต้องใช้ 3)"
const shortfallText = (r: { name: string; used: number; capacity: number; need: number }) =>
  r.used >= r.capacity
    ? `${r.name}เต็ม ${r.used}/${r.capacity}`
    : `${r.name}ไม่พอ ${r.used}/${r.capacity} (ต้องใช้ ${r.need})`
let idemKey = newIdempotencyKey()

const optionOf = (id: string) => catalog.value.find((c) => c.option_id === id)
// จัดกลุ่ม: หมวดหมู่ → บริการ → ช่วงเวลา (catalog เรียงตามหมวด/บริการ/นาทีมาแล้ว)
const catalogGroups = computed(() => {
  const cats: Array<{ name: string; services: Array<{ service_id: string; name: string; options: CatalogRow[] }> }> = []
  for (const row of catalog.value) {
    let cat = cats.find((c) => c.name === row.category_name)
    if (!cat) cats.push((cat = { name: row.category_name, services: [] }))
    let svc = cat.services.find((s) => s.service_id === row.service_id)
    if (!svc) cat.services.push((svc = { service_id: row.service_id, name: row.name, options: [] }))
    svc.options.push(row)
  }
  return cats
})
const countOf = (id: string) => picked.value.filter((x) => x === id).length

// การ์ดบริการเป็น dropdown: กดชื่อเพื่อเปิด/ปิดรายการเวลา
const openServices = ref(new Set<string>())
// เปิดแล้วเลื่อนการ์ดขึ้นไปอยู่บนสุดของจอ (ใต้แถบหัว — ดู scroll-mt ที่การ์ด)
async function toggleService(id: string, e: MouseEvent) {
  if (openServices.value.delete(id)) return
  openServices.value.add(id)
  const card = (e.currentTarget as HTMLElement).parentElement
  await nextTick()
  card?.scrollIntoView({ behavior: 'smooth', block: 'start' })
}
const total = computed(() => picked.value.reduce((sum, id) => sum + Number(optionOf(id)?.price ?? 0), 0))
const steps = computed(() => (checkinMode.value ? ['เลือกหมอ'] : ['เลือกบริการ', 'เลือกเวลา', 'เลือกหมอ']))
const stepIndex = computed(() => (checkinMode.value ? 0 : step.value - 2))
/** บริการของคนที่ idx (รับหน้าร้าน = ตัวเลือกที่กด · เช็กอิน = คิวที่สร้างจากการจอง) */
const personService = (idx: number) => {
  if (checkinMode.value) {
    const it = checkinBooking.value?.items[idx]
    return it ? `${it.service_name} ${formatDuration(it.duration_minutes)}` : ''
  }
  const o = optionOf(picked.value[idx]!)
  return o ? `${o.name} ${formatDuration(o.duration_minutes ?? 0)}` : ''
}

// ---------------------------------------------------------------------------
// ขั้นที่ 4: เลือกหมอต่อคน (ลูกค้าหน้าร้าน และลูกค้าจองหลังกดเช็กอิน)
//   เลือกหมอ = สร้างคิวแล้วเริ่มนวดทันที (queue_call_start เหมือนกด "เริ่มนวด" ในหน้าคิว)
//   "เลือกทีหลัง" = คิวรอเรียกตามปกติ
// ---------------------------------------------------------------------------
// none = ยังไม่ได้เลือก (ทำเหมือน later: คิวรอเรียกในหน้าคิว) · later = กด "เลือกหมอทีหลัง" เอง
type Assign = { kind: 'none' | 'later' | 'staff' | 'freelance'; employeeId: string | null; name: string; fuel: boolean }
const starting = (a: Assign) => a.kind === 'staff' || a.kind === 'freelance'
const assigns = ref<Assign[]>([])
const fuelSetting = ref(0)
// ติ๊ก “มีค่าน้ำมัน” ไว้ล่วงหน้า (ตั้งที่ตั้งค่าบริษัท)
const fuelDefault = ref(true)
const therapists = computed(() => board.value?.therapists ?? [])
const takenBy = (employeeId: string, idx: number) =>
  assigns.value.some((a, j) => j !== idx && a.kind === 'staff' && a.employeeId === employeeId)
type Therapist = (typeof therapists.value)[number]
/** สถานะของหมอบนการ์ด: ข้อความ + สีจุด · unavailable = กดไม่ได้ */
function therapistState(t: Therapist, idx: number) {
  if (t.busy_queue_number) return { text: `มีคิว ${formatQueueNumber(t.busy_queue_number)}`, dot: 'bg-muted-soft', unavailable: true }
  if (takenBy(t.employee_id, idx)) return { text: 'เลือกให้คนอื่นแล้ว', dot: 'bg-muted-soft', unavailable: true }
  if (t.on_shift) return { text: 'เข้างานแล้ว', dot: 'bg-success', unavailable: false }
  return { text: 'ยังไม่เช็คชื่อ', dot: 'bg-brand-accent', unavailable: false }
}
const isPicked = (a: Assign, t: Therapist) => a.kind === 'staff' && a.employeeId === t.employee_id
function chooseTherapist(idx: number, kind: Assign['kind'], employeeId: string | null = null) {
  const a = assigns.value[idx]!
  if (kind !== 'freelance') a.fuel = false
  else if (a.kind !== 'freelance') a.fuel = fuelDefault.value && fuelSetting.value > 0
  a.kind = kind
  a.employeeId = employeeId
}
const assignsReady = computed(() => assigns.value.every((a) => a.kind !== 'freelance' || a.name.trim().length > 0))
// โหลดไม่สำเร็จ ≠ ยังไม่ได้ตั้งค่า: ต้องบอก ไม่งั้นช่องค่าน้ำมันหมอวิ่งหายเงียบ ๆ
const fuelError = ref(false)
async function loadFuelSetting() {
  if (!company.value) return
  const { data, error } = await supabase.from('company_settings').select('*').eq('company_id', company.value.company_id).maybeSingle()
  fuelError.value = !!error
  if (!error) {
    fuelSetting.value = Number(data?.freelance_fuel_amount ?? 0)
    fuelDefault.value = data?.freelance_fuel_default ?? true
  }
}
async function goToTherapist() {
  if (!startAt.value) return
  step.value = 4
  assigns.value = picked.value.map(() => ({ kind: 'none', employeeId: null, name: '', fuel: false }))
  await loadFuelSetting()
}

// เช็กอิน: บันทึกเช็กอิน (สร้างคิว) → เริ่มนวดคิวที่เลือกหมอไว้ → หน้าเลขคิว
async function finishCheckin() {
  const b = checkinBooking.value
  if (!b) return
  saving.value = true
  try {
    createdBefore.value = new Set()
    created.value = (await must(supabase.rpc('pos_check_in_booking', { p_booking_id: b.booking_id }))) as unknown as PosOrder
    // คิวเรียงตามลำดับรายการในการจอง (คนที่ 1, 2, …)
    const fresh = created.value.items
      .filter((i) => i.queue_status !== 'CANCELLED')
      .sort((x, y) => x.queue_number - y.queue_number)
    let failed: string[] = []
    if (assigns.value.some(starting)) {
      failed = await startAssigned(fresh)
    }
    await load()
    created.value = board.value?.orders.find((o) => o.order_id === created.value?.order_id) ?? created.value
    checkinBooking.value = null
    show('done')
    if (failed.length) {
      message.value = { type: 'warning', text: `เริ่มนวดไม่สำเร็จ ยังรอเรียกอยู่ — เลือกหมอในหน้าคิว (${failed.join(' · ')})` }
    }
  } catch (e) {
    fail(e, 'เช็กอินไม่สำเร็จ')
  } finally {
    saving.value = false
  }
}

// เริ่มนวดคิวที่เลือกหมอไว้ (หลังสร้างคิวแล้ว) — ไม่สำเร็จ = คิวยังรอเรียก ให้เลือกหมอในหน้าคิว
async function startAssigned(items: PosOrder['items']) {
  const failed: string[] = []
  for (const [idx, a] of assigns.value.entries()) {
    const q = items[idx]
    if (!q || !starting(a)) continue
    const { error: err } = await supabase.rpc('queue_call_start', {
      p_queue_id: q.queue_id,
      p_employee_id: a.kind === 'staff' ? a.employeeId : null,
      p_confirm_off_shift: true,
      p_freelance_name: a.kind === 'freelance' ? a.name.trim() : null,
      p_with_fuel: a.kind === 'freelance' && a.fuel,
    })
    if (err) failed.push(`คิว ${formatQueueNumber(q.queue_number)}: ${errorText(err)}`)
  }
  return failed
}

async function startWalkIn(order: PosOrder | null = null) {
  checkinBooking.value = null
  addToOrder.value = order
  step.value = 2
  customerLabel.value = order?.customer_name ?? 'ลูกค้าทั่วไป'
  picked.value = []
  starts.value = []
  startAt.value = null
  idemKey = newIdempotencyKey()
  show('walkin')
  await loadCatalog()
}

async function loadCatalog() {
  catalogState.value = 'loading'
  const { data, error: err } = await supabase
    .from('v_public_branch_services')
    .select('*')
    .eq('branch_id', activeBranch.value!.branch_id)
    .order('category_sort_order').order('sort_order').order('duration_minutes')
  catalog.value = (data ?? []) as CatalogRow[]
  catalogState.value = err ? 'failed' : 'ready'
}

function removeOne(id: string) {
  const i = picked.value.lastIndexOf(id)
  if (i >= 0) picked.value.splice(i, 1)
}

function back() {
  if (checkinMode.value) {
    // ยังไม่ได้เช็กอิน: กลับไปรายชื่อลูกค้าที่จองไว้ การจองยังอยู่
    checkinBooking.value = null
    show('bookings')
  }
  else if (step.value === 4) step.value = 3
  else if (step.value === 3) step.value = 2
  else show('home')
}

// ขั้นที่ 3: โหลดเวลาว่างของวันนี้ (ตัวแรก = เร็วที่สุด เลือกให้อัตโนมัติ)
async function goToTime() {
  if (!picked.value.length || !activeBranch.value) return
  step.value = 3
  startAt.value = null
  idemKey = newIdempotencyKey()
  startsLoading.value = true
  startsFailed.value = false
  const { data, error: err } = await supabase.rpc('pos_available_starts', {
    p_branch_id: activeBranch.value.branch_id, p_option_ids: picked.value,
  })
  startsLoading.value = false
  startsFailed.value = !!err
  starts.value = err ? [] : ((data ?? []) as unknown as PosStartSlot[])
  // เริ่มที่ช่วงว่างช่วงแรก (ข้ามช่วงที่เต็ม)
  startAt.value = (starts.value.find((s) => !s.full) ?? starts.value[0])?.starts_at ?? null
}

async function submitWalkIn() {
  if (!startAt.value || !activeBranch.value) return
  saving.value = true
  try {
    createdBefore.value = new Set((addToOrder.value?.items ?? []).map((i) => i.queue_id))
    created.value = addToOrder.value
      ? ((await must(supabase.rpc('pos_add_order_items', {
          p_order_id: addToOrder.value.order_id,
          p_starts_at: startAt.value,
          p_option_ids: picked.value,
          p_idempotency_key: idemKey,
        }))) as unknown as PosOrder)
      : ((await must(supabase.rpc('pos_create_walkin', {
          p_branch_id: activeBranch.value.branch_id,
          p_customer_id: null, // ลูกค้าหน้าร้าน = ลูกค้าทั่วไป
          p_starts_at: startAt.value,
          p_option_ids: picked.value,
          p_note: null,
          p_idempotency_key: idemKey,
        }))) as unknown as PosOrder)
    // คิวใหม่เรียงตามลำดับที่เลือก (คนที่ 1, 2, …) → เริ่มนวดตามหมอที่เลือกไว้
    const fresh = created.value.items
      .filter((i) => !createdBefore.value.has(i.queue_id) && i.queue_status !== 'CANCELLED')
      .sort((a, b) => a.queue_number - b.queue_number)
    let failed: string[] = []
    if (assigns.value.some(starting)) {
      failed = await startAssigned(fresh)
      await load()
      created.value = board.value?.orders.find((o) => o.order_id === created.value!.order_id) ?? created.value
    }
    show('done')
    if (failed.length) {
      message.value = { type: 'warning', text: `เริ่มนวดไม่สำเร็จ ยังรอเรียกอยู่ — เลือกหมอในหน้าคิว (${failed.join(' · ')})` }
    }
    await load()
  } catch (e) {
    fail(e, 'สร้างคิวไม่สำเร็จ')
  } finally {
    saving.value = false
  }
}
</script>

<template>
  <div class="mx-auto max-w-4xl">
    <PageHeader v-if="screen === 'home'" title="หน้าร้าน" />
    <h1 v-else class="sr-only">หน้าร้าน {{ activeBranch?.name }}</h1>
    <MessageAlert :message="message" class="mb-4" @close="message = null" />
    <Alert v-if="error" variant="destructive" class="mb-4"><AlertDescription>{{ error }}</AlertDescription></Alert>
    <LoadingBar v-if="loading" class="mb-4" />

    <!-- ================================ หน้าหลัก ================================ -->
    <div v-if="screen === 'home'" class="grid gap-6">
      <div class="grid gap-3">
        <button
          type="button"
          class="flex min-h-24 items-center gap-4 rounded-2xl bg-primary p-4 text-left text-primary-foreground shadow-soft transition-colors hover:bg-primary-hover focus-visible:ring-3 focus-visible:ring-ring/60 focus-visible:outline-none"
          @click="startWalkIn()"
        >
          <span class="grid size-14 shrink-0 place-items-center rounded-full bg-white/20"><UserPlus class="size-7" /></span>
          <span class="min-w-0 flex-1">
            <span class="block text-xl leading-snug font-semibold">รับลูกค้าใหม่</span>
            <span class="block text-[15px] opacity-90">ไม่ได้จอง</span>
          </span>
        </button>
        <button
          type="button"
          class="flex min-h-24 items-center gap-4 rounded-2xl border border-border bg-card p-4 text-left shadow-soft transition-colors hover:border-input hover:bg-muted focus-visible:ring-3 focus-visible:ring-ring/60 focus-visible:outline-none"
          @click="show('bookings')"
        >
          <span class="grid size-14 shrink-0 place-items-center rounded-full bg-secondary text-primary"><CalendarCheck class="size-7" /></span>
          <span class="min-w-0 flex-1">
            <span class="block text-xl leading-snug font-semibold text-heading">ลูกค้าที่จองไว้</span>
            <span class="block text-[15px] text-muted-foreground">รอเช็กอิน</span>
          </span>
          <!-- จำนวนรอเช็กอิน แยกไว้ขวามือ · มีคนรอ = เน้นสี -->
          <span class="grid shrink-0 justify-items-center border-l border-border pl-4">
            <span class="num text-4xl leading-none font-semibold" :class="awaiting.length ? 'text-primary' : 'text-muted-foreground'">{{ bookingsFailed ? '?' : awaiting.length }}</span>
            <span class="text-[13px] text-muted-foreground">คน</span>
          </span>
        </button>
        <div v-if="bookingsFailed" class="flex items-center justify-between gap-3 rounded-xl border border-destructive/40 bg-destructive/5 px-4 py-3 text-[15px]" role="alert">
          <span class="text-heading">โหลดรายชื่อคนจองไม่สำเร็จ</span>
          <Button variant="outline" size="sm" class="bg-card" @click="loadBookings">ลองใหม่</Button>
        </div>
      </div>

      <!-- เตียงและอุปกรณ์ตอนนี้ -->
      <ResourceGrid :resources="resources" :loading="!resources" />

    </div>

    <!-- ============================ ลูกค้าที่จองไว้ ============================ -->
    <div v-else-if="screen === 'bookings'" class="grid gap-4">
      <div class="flex items-center gap-2">
        <Button variant="ghost" size="icon" aria-label="กลับ" @click="show('home')"><ArrowLeft class="size-5" /></Button>
        <h2 class="m-0 text-lg font-semibold">ลูกค้าที่จองไว้วันนี้</h2>
      </div>
      <div v-if="bookingsFailed" class="grid justify-items-center gap-3 rounded-xl border border-destructive/40 bg-destructive/5 px-4 py-6 text-[15px]" role="alert">
        <p class="m-0 text-heading">โหลดรายชื่อคนจองไม่สำเร็จ</p>
        <Button variant="outline" class="bg-card" @click="loadBookings">ลองใหม่</Button>
      </div>
      <p v-else-if="!awaiting.length" class="m-0 rounded-xl border border-dashed border-input px-4 py-8 text-center text-[15px] text-muted-foreground">
        ไม่มีลูกค้าที่รอเช็กอิน
      </p>
      <ul v-else class="m-0 grid list-none gap-2 p-0">
        <li v-for="b in awaiting" :key="b.booking_id" class="flex flex-wrap items-center justify-between gap-3 rounded-xl border border-border bg-card px-4 py-3.5">
          <div class="flex min-w-0 items-center gap-4">
            <span class="num shrink-0 rounded-lg bg-secondary px-3 py-1.5 text-lg font-semibold text-heading">{{ bangkokTime(b.starts_at) }}</span>
            <div class="min-w-0">
              <p class="m-0 text-[15px] font-semibold text-heading">{{ b.customer_name }}</p>
              <p class="m-0 text-sm text-muted-foreground">{{ b.items.map((i) => `${i.service_name} ${formatDuration(i.duration_minutes)}`).join(' · ') }}</p>
            </div>
          </div>
          <Button :disabled="saving" @click="checkIn(b)"><Check /> เช็กอิน</Button>
        </li>
      </ul>
    </div>

    <!-- ========================== รับลูกค้า (ทีละขั้น) ========================== -->
    <div v-else-if="screen === 'walkin'" class="grid gap-5 pb-24">
      <div class="grid gap-3">
        <div class="flex items-center gap-2">
          <Button variant="ghost" size="icon" :aria-label="checkinMode ? 'ย้อนกลับ' : stepIndex === 0 ? 'ยกเลิก' : 'ย้อนกลับ'" @click="back">
            <X v-if="stepIndex === 0 && !checkinMode" class="size-5" /><ArrowLeft v-else class="size-5" />
          </Button>
          <h2 class="m-0 text-lg font-semibold">{{ checkinMode ? `เช็กอิน · ${customerLabel}` : addToOrder ? `เพิ่มบริการ · ${customerLabel}` : 'รับลูกค้าใหม่' }}</h2>
        </div>
        <!-- ตัวบอกขั้น -->
        <ol v-if="!checkinMode" class="m-0 flex list-none gap-2 p-0" :aria-label="`ขั้นที่ ${stepIndex + 1} จาก ${steps.length}`">
          <li v-for="(t, i) in steps" :key="t" class="flex flex-1 flex-col gap-1">
            <span class="h-1.5 rounded-full" :class="i <= stepIndex ? 'bg-primary' : 'bg-secondary'" />
            <span class="text-[13px]" :class="i === stepIndex ? 'font-semibold text-heading' : 'text-muted-foreground'">{{ i + 1 }}. {{ t }}</span>
          </li>
        </ol>
      </div>

      <!-- ขั้นที่ 2: เลือกบริการ -->
      <template v-if="step === 2">
        <p class="m-0 text-[15px] text-muted-foreground">กดชื่อบริการเพื่อดูเวลาและราคา แล้วกด “เพิ่ม” · มากันหลายคน กดซ้ำได้ (1 ครั้ง = 1 คน)</p>
        <LoadingBar v-if="catalogState === 'loading'" />
        <div v-else-if="catalogState === 'failed'" class="grid justify-items-center gap-3 rounded-xl border border-destructive/40 bg-destructive/5 px-4 py-6 text-[15px]" role="alert">
          <p class="m-0 text-heading">โหลดรายการบริการไม่สำเร็จ</p>
          <Button variant="outline" class="bg-card" @click="loadCatalog">ลองใหม่</Button>
        </div>
        <p v-else-if="!catalog.length" class="m-0 rounded-xl border border-dashed border-input px-4 py-8 text-center text-[15px] text-muted-foreground">ยังไม่มีบริการที่เปิดขายในสาขานี้</p>

        <!-- หมวดหมู่ → บริการ (การ์ด) → เวลา/ราคา (ปุ่ม) -->
        <section v-for="cat in catalogGroups" :key="cat.name" class="grid gap-2" :aria-label="cat.name">
          <!-- หัวหมวดหมู่: ตัวอักษรใหญ่ + เส้นคั่น ไม่มีกล่อง (ไม่ให้ดูเป็นการ์ดบริการอีกใบ) -->
          <h3 class="m-0 mt-4 flex items-center gap-3 text-lg font-semibold text-primary">
            {{ cat.name }} <span class="h-0.5 flex-1 rounded-full bg-primary/25" aria-hidden="true" />
          </h3>
          <div class="grid grid-cols-1 items-start gap-2 sm:grid-cols-2">
            <div
              v-for="s in cat.services"
              :key="s.service_id"
              class="grid scroll-mt-24 content-start rounded-xl border bg-card p-4 transition-colors"
              :class="s.options.some((o) => countOf(o.option_id)) ? 'border-primary ring-1 ring-primary/30' : 'border-border'"
            >
              <button
                type="button"
                class="-m-4 flex min-h-16 items-center gap-2 rounded-xl p-4 text-left focus-visible:ring-3 focus-visible:ring-ring/60 focus-visible:outline-none"
                :aria-expanded="openServices.has(s.service_id)"
                @click="toggleService(s.service_id, $event)"
              >
                <span class="min-w-0 flex-1">
                  <span class="block text-xl font-semibold text-heading">{{ s.name }}</span>
                  <span class="num block text-sm text-muted-foreground">เริ่ม {{ formatBaht(Math.min(...s.options.map((o) => Number(o.price)))) }}</span>
                </span>
                <!-- ปิดอยู่แต่เลือกไว้แล้ว: บอกจำนวนคนที่หัวการ์ด -->
                <Badge v-if="s.options.some((o) => countOf(o.option_id))" class="num">{{ s.options.reduce((n, o) => n + countOf(o.option_id), 0) }} คน</Badge>
                <ChevronDown class="size-5 shrink-0 text-muted-foreground transition-transform" :class="openServices.has(s.service_id) ? 'rotate-180' : ''" />
              </button>
              <!-- แถวละ 1 ตัวเลือกเวลา: ซ้าย = เวลา/ราคา · ขวา = "+ เพิ่ม" หรือตัวนับ − n คน + -->
              <ul v-if="openServices.has(s.service_id)" class="m-0 mt-4 grid list-none gap-1.5 p-0">
                <li
                  v-for="o in s.options"
                  :key="o.option_id"
                  class="grid min-h-12 grid-cols-[4.75rem_minmax(max-content,1fr)_auto] items-center gap-2 rounded-lg px-2.5 py-1.5 transition-colors"
                  :class="countOf(o.option_id) ? 'bg-secondary' : 'bg-muted/50'"
                >
                  <!-- คอลัมน์: เวลา (กว้างคงที่) | ราคา (ชิดขวา ตัวเลขตรงหลักกัน) | ปุ่ม -->
                  <span class="flex items-center gap-1.5 text-[15px] leading-none font-medium text-heading">
                    <Clock class="size-4 shrink-0 text-brand-accent" /> {{ formatDuration(o.duration_minutes) }}
                  </span>
                  <span class="num text-right text-[15px] leading-none font-semibold text-heading tabular-nums">{{ formatBaht(Number(o.price)) }}</span>

                  <Button
                    v-if="!countOf(o.option_id)"
                    variant="outline"
                    size="sm"
                    class="bg-card"
                    :disabled="picked.length >= 10"
                    :aria-label="`เพิ่ม ${s.name} ${formatDuration(o.duration_minutes)}`"
                    @click="picked.push(o.option_id)"
                  ><Plus /> เพิ่ม</Button>
                  <div v-else class="flex items-center gap-0.5" role="group" :aria-label="`จำนวน ${s.name} ${formatDuration(o.duration_minutes)}`">
                    <Button variant="outline" size="icon-sm" class="bg-card text-lg" aria-label="ลด 1 คน" @click="removeOne(o.option_id)">−</Button>
                    <span class="min-w-9 text-center text-[15px] whitespace-nowrap text-heading"><span class="num font-semibold">{{ countOf(o.option_id) }}</span> คน</span>
                    <Button size="icon-sm" aria-label="เพิ่ม 1 คน" :disabled="picked.length >= 10" @click="picked.push(o.option_id)"><Plus /></Button>
                  </div>
                </li>
              </ul>
            </div>
          </div>
        </section>
        <!-- ที่ว่างท้ายหน้า ให้การ์ดท้าย ๆ เลื่อนขึ้นไปบนสุดได้ -->
        <div v-if="openServices.size" class="h-[55dvh]" aria-hidden="true" />
      </template>

      <!-- ขั้นที่ 4: เลือกหมอ (ต่อคน) -->
      <template v-else-if="step === 4">
        <p class="m-0 text-[15px] text-muted-foreground">
          เลือกหมอให้แต่ละคน — <span class="font-medium text-heading">เลือกหมอแล้วจะเริ่มนวดทันที</span> ถ้าหมอยังไม่ว่าง กด “เลือกหมอทีหลัง” แล้วไปเลือกในหน้าคิว
        </p>
        <section v-for="(a, idx) in assigns" :key="idx" class="grid gap-3 rounded-xl border border-border bg-card p-4" :aria-label="`หมอของคนที่ ${idx + 1}`">
          <p class="m-0 text-[15px] font-semibold text-heading">
            คนที่ {{ idx + 1 }} <span class="font-normal text-muted-foreground">· {{ personService(idx) }}</span>
          </p>
          <div class="grid gap-3" role="radiogroup" :aria-label="`หมอของคนที่ ${idx + 1}`">
            <!-- หมอในร้าน: การ์ดใหญ่ ชื่อ + จุดสถานะ · ที่เลือก = พื้นน้ำตาลเข้ม + เครื่องหมายถูก -->
            <div v-if="therapists.length" class="grid grid-cols-2 gap-2 sm:grid-cols-3 lg:grid-cols-4">
              <button
                v-for="t in therapists"
                :key="t.employee_id"
                type="button"
                role="radio"
                :aria-checked="isPicked(a, t)"
                :disabled="therapistState(t, idx).unavailable"
                class="flex min-h-16 items-center gap-2 rounded-xl border-2 px-3 py-2.5 text-left transition-colors focus-visible:ring-3 focus-visible:ring-ring/50 focus-visible:outline-none disabled:cursor-not-allowed"
                :class="isPicked(a, t)
                  ? 'border-primary bg-primary text-primary-foreground shadow-soft'
                  : therapistState(t, idx).unavailable
                    ? 'border-transparent bg-muted text-muted-foreground'
                    : 'border-border bg-background text-heading hover:border-primary/60'"
                @click="chooseTherapist(idx, 'staff', t.employee_id)"
              >
                <span class="grid min-w-0 flex-1 gap-1">
                  <span class="truncate text-base leading-tight font-semibold">{{ t.nickname }}</span>
                  <span class="flex items-center gap-1.5 text-[13px] leading-tight">
                    <span class="size-2 shrink-0 rounded-full" :class="isPicked(a, t) ? 'bg-primary-foreground' : therapistState(t, idx).dot" aria-hidden="true" />
                    <span class="truncate">{{ therapistState(t, idx).text }}</span>
                  </span>
                </span>
                <Check v-if="isPicked(a, t)" class="size-5 shrink-0" aria-hidden="true" />
              </button>
            </div>
            <!-- ทางเลือกอื่น: แยกจากรายชื่อหมอด้วยเส้นคั่น -->
            <div class="flex flex-wrap items-center gap-2 border-t border-border pt-3">
              <span class="mr-1 text-sm text-muted-foreground">หรือ</span>
              <button
                type="button"
                role="radio"
                :aria-checked="a.kind === 'freelance'"
                class="flex h-11 items-center gap-1.5 rounded-full border border-dashed px-4 text-[15px] transition-colors focus-visible:ring-3 focus-visible:ring-ring/50 focus-visible:outline-none"
                :class="a.kind === 'freelance' ? 'border-solid border-primary bg-secondary font-medium text-heading' : 'border-input bg-background text-foreground hover:text-heading'"
                @click="chooseTherapist(idx, 'freelance')"
              ><Check v-if="a.kind === 'freelance'" class="size-4" aria-hidden="true" /><UserPlus v-else class="size-4" aria-hidden="true" /> หมอวิ่ง</button>
              <button
                type="button"
                role="radio"
                :aria-checked="a.kind === 'later'"
                class="flex h-11 items-center gap-1.5 rounded-full border px-4 text-[15px] transition-colors focus-visible:ring-3 focus-visible:ring-ring/50 focus-visible:outline-none"
                :class="a.kind === 'later' ? 'border-primary bg-secondary font-medium text-heading' : 'border-border bg-background text-foreground hover:text-heading'"
                @click="chooseTherapist(idx, 'later')"
              ><Check v-if="a.kind === 'later'" class="size-4" aria-hidden="true" /><Clock v-else class="size-4" aria-hidden="true" /> เลือกหมอทีหลัง</button>
            </div>
          </div>
          <div v-if="a.kind === 'freelance'" class="grid gap-2 sm:grid-cols-[minmax(0,1fr)_auto] sm:items-end">
            <TextField v-model="a.name" label="ชื่อหมอวิ่ง" maxlength="60" placeholder="ชื่อเล่น" />
            <CheckboxField
              v-if="fuelSetting > 0"
              v-model="a.fuel"
              :label="`มีค่าน้ำมัน ${formatBaht(fuelSetting)}`"
              class="sm:pb-2.5"
            />
            <p v-else-if="fuelError" class="m-0 text-sm text-danger-ink sm:pb-2.5">โหลดค่าน้ำมันไม่สำเร็จ กลับไปขั้นก่อนหน้าแล้วเข้ามาใหม่</p>
          </div>
        </section>
      </template>

      <!-- ขั้นที่ 3: เวลา -->
      <template v-else>
        <div class="grid gap-1 rounded-xl border border-border bg-card px-4 py-3 text-[15px]">
          <p class="m-0 text-muted-foreground">ลูกค้า: <span class="font-medium text-heading">{{ customerLabel }}</span></p>
          <p v-for="(id, idx) in picked" :key="idx" class="m-0 text-heading">
            คนที่ {{ idx + 1 }} · {{ optionOf(id)?.name }} {{ formatDuration(optionOf(id)?.duration_minutes ?? 0) }}
          </p>
        </div>
        <div class="grid gap-2">
          <p class="m-0 text-[15px] font-medium text-heading">เริ่มกี่โมง <span v-if="starts.length" class="font-normal text-muted-foreground">(ตั้งเป็นเวลาปัจจุบันไว้ให้แล้ว)</span></p>
          <LoadingBar v-if="startsLoading" />
          <div v-if="starts.length" class="grid max-w-sm grid-cols-2 gap-3">
            <SelectField v-model="startHour" :items="hourItems" item-title="title" item-value="value" label="ชั่วโมง" content-class="max-h-60" />
            <SelectField v-model="startMinute" :items="minuteItems" item-title="title" item-value="value" label="นาที" content-class="max-h-60" />
          </div>
          <div v-if="slotFull" class="grid max-w-sm gap-1 rounded-xl border border-destructive/40 bg-destructive/5 px-4 py-3 text-[15px]" role="alert">
            <p class="m-0 font-medium text-heading">เวลา <span class="num">{{ currentSlot?.time }}</span> เต็ม เลือกเวลาอื่น</p>
            <p v-for="r in currentSlot?.resources" :key="r.name" class="m-0 text-muted-foreground"><span class="num">{{ shortfallText(r) }}</span></p>
          </div>
          <div v-else-if="startsFailed" class="grid max-w-sm justify-items-center gap-3 rounded-xl border border-destructive/40 bg-destructive/5 px-4 py-5 text-[15px]" role="alert">
            <p class="m-0 text-heading">โหลดเวลาว่างไม่สำเร็จ</p>
            <Button variant="outline" class="bg-card" @click="goToTime">ลองใหม่</Button>
          </div>
          <p v-else-if="!startsLoading && !starts.length" class="m-0 rounded-xl border border-dashed border-input px-4 py-6 text-center text-[15px] text-muted-foreground">
            วันนี้ไม่มีเวลาว่างสำหรับบริการนี้แล้ว
          </p>
        </div>
      </template>

      <!-- แถบล่าง: ยอดรวม + ปุ่มไปต่อ (ปุ่มหลักปุ่มเดียว) -->
      <div v-if="step > 2 || picked.length || checkinMode" class="fixed inset-x-0 bottom-[calc(4.25rem+env(safe-area-inset-bottom))] z-30 border-t border-border bg-background/95 px-4 py-3 backdrop-blur-sm md:bottom-0 md:pl-[calc(76px+1.5rem)] xl:pl-[calc(var(--sidebar-width)+0.5rem)]">
        <div class="mx-auto flex max-w-4xl items-center justify-between gap-3">
          <span class="text-[15px] text-muted-foreground">
            <template v-if="checkinMode"><span class="num text-heading">{{ checkinBooking?.items.length }}</span> คน · {{ customerLabel }}</template>
            <template v-else-if="picked.length"><span class="num text-heading">{{ picked.length }}</span> คน · รวม <span class="num text-lg font-semibold text-heading">{{ formatBaht(total) }}</span></template>
            <template v-else>ยังไม่ได้เลือกบริการ</template>
          </span>
          <Button v-if="step === 2" size="lg" :disabled="!picked.length" @click="goToTime">ถัดไป <ChevronRight /></Button>
          <Button v-else-if="step === 3" size="lg" :disabled="!startAt || slotFull" @click="goToTherapist">ถัดไป <ChevronRight /></Button>
          <Button v-else-if="checkinMode" size="lg" :disabled="!assignsReady || saving" @click="finishCheckin">
            <Check /> {{ saving ? 'กำลังเช็กอิน…' : assigns.some(starting) ? 'เช็กอิน เริ่มนวด' : 'เช็กอิน' }}
          </Button>
          <Button v-else size="lg" :disabled="!startAt || slotFull || !assignsReady || saving" @click="submitWalkIn">
            <Check /> {{ saving ? 'กำลังสร้างคิว…' : assigns.some(starting) ? 'ยืนยัน เริ่มนวด' : 'ยืนยัน สร้างคิว' }}
          </Button>
        </div>
      </div>
    </div>

    <!-- =============================== เลขคิว =============================== -->
    <div v-else class="grid justify-items-center gap-5 py-8 text-center" aria-live="polite">
      <span class="grid size-14 place-items-center rounded-full bg-success-soft text-success-ink"><Check class="size-8" /></span>
      <div>
        <h2 class="m-0 text-xl font-semibold">สร้างคิวแล้ว</h2>
        <p class="m-0 text-[15px] text-muted-foreground">แจ้งเลขคิวให้ลูกค้า · {{ created?.customer_name ?? 'ลูกค้าทั่วไป' }}</p>
      </div>
      <div class="flex flex-wrap justify-center gap-3">
        <div v-for="i in newQueues" :key="i.queue_id" class="min-w-44 rounded-xl border border-border bg-card px-6 py-4 shadow-soft">
          <p class="num m-0 text-5xl leading-none font-semibold text-heading">{{ formatQueueNumber(i.queue_number) }}</p>
          <p class="m-0 mt-2 text-[15px] text-heading">{{ i.service_name }} {{ formatDuration(i.duration_minutes) }}</p>
          <p class="m-0 text-sm text-muted-foreground">เริ่มประมาณ <span class="num">{{ bangkokTime(i.planned_starts_at) }}</span></p>
        </div>
      </div>
      <p v-if="countdown > 0" class="m-0 text-[15px] text-muted-foreground">
        กำลังไปหน้าคิวใน <span class="num font-semibold text-heading">{{ countdown }}</span> วินาที…
      </p>
      <div class="flex flex-wrap justify-center gap-2">
        <Button size="lg" @click="goToQueue">ไปหน้าคิวเลย</Button>
        <Button size="lg" variant="outline" @click="startWalkIn()"><UserPlus /> รับลูกค้าคนต่อไป</Button>
      </div>
    </div>
  </div>
</template>
