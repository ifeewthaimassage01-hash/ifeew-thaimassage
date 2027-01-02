<script setup lang="ts">
// เจ้าของร้านแก้คิวที่นวดเสร็จแล้ว: หมอ / บริการ / วิธีรับเงิน (migration 087–088)
//   สิทธิ์และกติกาทั้งหมดบังคับที่ฐานข้อมูล — หน้านี้แค่แสดงและส่งคำสั่ง
import { CircleCheck } from '@lucide/vue'
import { bangkokTime, formatBaht, formatDuration } from '@ifeew/shared'

type Method = 'CASH' | 'BANK_TRANSFER' | 'QR'
type EditContext = {
  queue_id: string
  queue_status: string
  period_locked: boolean
  handover: boolean
  employee_id: string | null
  freelance_name: string | null
  has_fuel: boolean
  fuel_setting: number
  therapists: Array<{ employee_id: string; nickname: string }>
  tip_unpaid: number
  tip_paid: number
  has_other_queues: boolean
  invoice_id: string | null
  refunded: boolean
  payments: Array<{ payment_id: string; method: Method; amount: number; received_at: string; period_locked: boolean }>
  history: Array<{ kind: 'THERAPIST' | 'PAYMENT_METHOD' | 'SERVICE'; from: string; to: string; reason: string; by: string | null; at: string }>
}

type ServiceOptions = {
  current_option_id: string
  options: Array<{ option_id: string; name: string; duration_minutes: number; price: number; paid_change: number }>
}

const props = defineProps<{ queueId: string | null; title: string }>()
const emit = defineEmits<{ close: []; saved: [] }>()

const supabase = useSupabaseClient()
const { callForm } = useEdgeFunction()
const { run } = useStepUp()

const methodLabel: Record<Method, string> = { CASH: 'เงินสด', BANK_TRANSFER: 'โอน', QR: 'QR' }

const ctx = ref<EditContext | null>(null)
const loading = ref(false)
const loadError = ref<string | null>(null)
const message = ref<{ type: 'success' | 'error'; text: string } | null>(null)
const saving = ref(false)

const tab = ref<'therapist' | 'service' | 'payment'>('therapist')
const services = ref<ServiceOptions | null>(null)
const servicesError = ref<string | null>(null)
const optionId = ref<string | null>(null)
const moneyConfirmed = ref(false)
const form = reactive({ kind: 'regular' as 'regular' | 'freelance', employeeId: null as string | null, name: '', fuel: false, moveTip: false })
const paymentId = ref<string | null>(null)
const method = ref<Method | null>(null)
const slipId = ref<string | null>(null)
const uploading = ref(false)
const reason = ref('')

function resetForm(c: EditContext) {
  form.kind = c.employee_id ? 'regular' : 'freelance'
  form.employeeId = c.employee_id
  form.name = c.freelance_name ?? ''
  form.fuel = c.has_fuel
  form.moveTip = false
  paymentId.value = c.payments[0]?.payment_id ?? null
  method.value = null
  slipId.value = null
  slipCount.value = 0
  reason.value = ''
  optionId.value = null
  moneyConfirmed.value = false
}

// แยกโหลด: ถ้ายังไม่มี migration 088 แท็บหมอ/วิธีรับเงินยังใช้ได้
async function loadServices(id: string) {
  services.value = null
  servicesError.value = null
  try {
    const data = (await must(supabase.rpc('owner_queue_service_options', { p_queue_id: id }))) as unknown as ServiceOptions
    if (props.queueId === id) services.value = data
  } catch (e) {
    servicesError.value = (e as { code?: string }).code === 'PGRST202'
      ? 'ยังแก้บริการไม่ได้: ฐานข้อมูลยังไม่ได้อัปเดต (migration 088)'
      : errorText(e, 'โหลดรายการบริการไม่สำเร็จ')
  }
}

async function load(id: string) {
  loading.value = true
  loadError.value = null
  try {
    const data = (await must(supabase.rpc('owner_queue_edit_context', { p_queue_id: id }))) as unknown as EditContext
    if (props.queueId !== id) return
    ctx.value = data
    resetForm(data)
    loadServices(id)
  } catch (e) {
    // PGRST202 = ยังไม่มีฟังก์ชันในฐานข้อมูล (ยังไม่ได้รัน migration 087)
    loadError.value = (e as { code?: string }).code === 'PGRST202'
      ? 'ยังแก้ไขไม่ได้: ฐานข้อมูลยังไม่ได้อัปเดต (migration 087)'
      : errorText(e, 'โหลดข้อมูลไม่สำเร็จ')
  } finally {
    loading.value = false
  }
}

watch(
  () => props.queueId,
  (id) => {
    ctx.value = null
    message.value = null
    tab.value = 'therapist'
    if (id) load(id)
  },
  { immediate: true },
)

const reasonOk = computed(() => reason.value.trim().length >= 3)

// ---------- หมอ ----------
// หมอคนปัจจุบันอาจย้ายสาขา/ปิดใช้งานไปแล้ว จึงไม่อยู่ในรายชื่อ — เลือกคนอื่นได้ตามปกติ
const therapistItems = computed(() => (ctx.value?.therapists ?? []).map((t) => ({ value: t.employee_id, title: t.nickname })))
const personChanged = computed(() => {
  const c = ctx.value
  if (!c) return false
  return form.kind === 'regular' ? form.employeeId !== c.employee_id : c.employee_id !== null || form.name.trim() !== c.freelance_name
})
const fuelOn = computed(() => form.kind === 'freelance' && form.fuel)
const canSaveTherapist = computed(() => {
  const c = ctx.value
  if (!c || c.period_locked || c.handover || !reasonOk.value) return false
  if (form.kind === 'regular' ? !form.employeeId : !form.name.trim()) return false
  return personChanged.value || fuelOn.value !== c.has_fuel
})

// ---------- บริการ ----------
const serviceItems = computed(() =>
  (services.value?.options ?? []).map((o) => ({ value: o.option_id, title: `${o.name} ${formatDuration(o.duration_minutes)} · ${formatBaht(Number(o.price))}` })),
)
const option = computed(() => services.value?.options.find((o) => o.option_id === optionId.value) ?? null)
const paidChange = computed(() => Number(option.value?.paid_change ?? 0))
watch(optionId, () => (moneyConfirmed.value = false))
const canSaveService = computed(() => {
  const c = ctx.value
  if (!c || c.period_locked || c.handover || c.refunded || !option.value || !reasonOk.value) return false
  return paidChange.value === 0 || moneyConfirmed.value
})
const canSave = computed(() =>
  tab.value === 'therapist' ? canSaveTherapist.value : tab.value === 'service' ? canSaveService.value : canSavePayment.value,
)

// ---------- วิธีรับเงิน ----------
const payment = computed(() => ctx.value?.payments.find((p) => p.payment_id === paymentId.value) ?? null)
const methodItems = computed(() =>
  (['CASH', 'BANK_TRANSFER', 'QR'] as Method[]).filter((m) => m !== payment.value?.method).map((m) => ({ value: m, label: methodLabel[m] })),
)
const paymentItems = computed(() =>
  (ctx.value?.payments ?? []).map((p) => ({ value: p.payment_id, title: `${methodLabel[p.method]} ${formatBaht(Number(p.amount))} · ${bangkokTime(p.received_at)} น.` })),
)
const needsSlip = computed(() => payment.value?.method === 'CASH' && !!method.value && method.value !== 'CASH')
watch(paymentId, () => {
  method.value = null
  slipId.value = null
  slipCount.value = 0
})
const canSavePayment = computed(() => {
  if (!ctx.value || ctx.value.refunded || !payment.value || payment.value.period_locked || !method.value || !reasonOk.value) return false
  return !needsSlip.value || !!slipId.value
})

// แนบได้หลายรูป (ลูกค้าแบ่งโอน) — ผลตรวจล่าสุดถือรูปครบทุกใบ
const MAX_SLIPS = 5
const slipCount = ref(0)
function clearSlips() {
  slipId.value = null
  slipCount.value = 0
}
async function onSlipSelected(files: File[]) {
  if (!ctx.value?.invoice_id || !payment.value) return
  if (slipCount.value + files.length > MAX_SLIPS) {
    message.value = { type: 'error', text: `แนบสลิปได้สูงสุด ${MAX_SLIPS} รูป` }
    return
  }
  const forPayment = payment.value.payment_id
  uploading.value = true
  message.value = null
  try {
    const body = new FormData()
    for (const file of files) body.append('file', file)
    if (slipId.value) body.append('previous_slip_check_id', slipId.value)
    body.append('invoice_id', ctx.value.invoice_id)
    body.append('amount', String(payment.value.amount))
    const check = await callForm<{ slip_check_id: string; slip_paths?: string[] }>('pos-payment-slip', body)
    if (paymentId.value === forPayment) {
      slipId.value = check.slip_check_id
      slipCount.value = check.slip_paths?.length ?? 1
    }
  } catch (err) {
    message.value = { type: 'error', text: edgeErrorText(err, 'อัปโหลดสลิปไม่สำเร็จ') }
  } finally {
    uploading.value = false
  }
}

async function save() {
  const c = ctx.value
  if (!c || saving.value) return
  saving.value = true
  message.value = null
  try {
    if (tab.value === 'therapist') {
      await run(() => must(supabase.rpc('owner_edit_queue_therapist', {
        p_queue_id: c.queue_id,
        p_employee_id: form.kind === 'regular' ? form.employeeId : null,
        p_freelance_name: form.kind === 'freelance' ? form.name.trim() : null,
        p_with_fuel: fuelOn.value,
        p_move_tip: form.moveTip,
        p_reason: reason.value.trim(),
      })))
    } else if (tab.value === 'service') {
      await run(() => must(supabase.rpc('owner_edit_queue_service', {
        p_queue_id: c.queue_id,
        p_option_id: option.value!.option_id,
        p_money_confirmed: moneyConfirmed.value,
        p_reason: reason.value.trim(),
      })))
    } else {
      await run(() => must(supabase.rpc('owner_edit_payment_method', {
        p_payment_id: payment.value!.payment_id,
        p_method: method.value!,
        p_slip_check_id: needsSlip.value ? slipId.value : null,
        p_reason: reason.value.trim(),
      })))
    }
    emit('saved')
    await load(c.queue_id)
    message.value = { type: 'success', text: 'บันทึกการแก้ไขแล้ว' }
  } catch (e) {
    message.value = { type: 'error', text: errorText(e, 'บันทึกไม่สำเร็จ') }
  } finally {
    saving.value = false
  }
}
</script>

<template>
  <Dialog :open="!!queueId" @update:open="(v) => !v && emit('close')">
    <DialogContent class="max-h-[90dvh] grid-rows-[auto_minmax(0,1fr)_auto] sm:max-w-md">
      <DialogHeader>
        <DialogTitle>แก้ไข {{ title }}</DialogTitle>
        <DialogDescription>เฉพาะเจ้าของร้าน · ระบบเก็บประวัติทุกครั้งที่แก้</DialogDescription>
      </DialogHeader>

      <div class="-mx-6 grid grid-cols-1 content-start gap-4 overflow-y-auto px-6">
        <p v-if="loading && !ctx" class="m-0 text-sm text-muted-foreground">กำลังโหลด…</p>
        <Alert v-if="loadError" variant="destructive"><AlertDescription>{{ loadError }}</AlertDescription></Alert>

        <template v-if="ctx">
          <SegmentedControl v-model="tab" :items="[{ value: 'therapist', label: 'หมอ' }, { value: 'service', label: 'บริการ' }, { value: 'payment', label: 'วิธีรับเงิน' }]" label="สิ่งที่จะแก้" />

          <template v-if="tab === 'therapist'">
            <Alert v-if="ctx.period_locked" variant="warning"><AlertDescription>งวดบัญชีของเดือนนี้ปิดแล้ว แก้ไม่ได้</AlertDescription></Alert>
            <Alert v-else-if="ctx.handover" variant="warning"><AlertDescription>คิวนี้มีการเปลี่ยนหมอกลางคัน ยังแก้หมอไม่ได้</AlertDescription></Alert>
            <template v-else>
              <SegmentedControl v-model="form.kind" :items="[{ value: 'regular', label: 'หมอประจำ' }, { value: 'freelance', label: 'หมอวิ่ง' }]" label="ประเภทหมอ" />
              <SelectField v-if="form.kind === 'regular'" v-model="form.employeeId" label="หมอ" :items="therapistItems" placeholder="เลือกหมอ" />
              <template v-else>
                <TextField v-model="form.name" label="ชื่อหมอวิ่ง" maxlength="60" autocomplete="off" />
                <CheckboxField
                  v-model="form.fuel"
                  :disabled="!ctx.has_fuel && Number(ctx.fuel_setting) <= 0"
                  :label="Number(ctx.fuel_setting) > 0 ? `มีค่าน้ำมัน ${formatBaht(Number(ctx.fuel_setting))}` : 'มีค่าน้ำมัน'"
                />
              </template>

              <template v-if="personChanged">
                <Alert v-if="Number(ctx.tip_paid) > 0" variant="warning">
                  <AlertDescription>ทิป {{ formatBaht(Number(ctx.tip_paid)) }} จ่ายให้หมอคนเดิมไปแล้ว จะไม่ย้าย</AlertDescription>
                </Alert>
                <template v-if="Number(ctx.tip_unpaid) > 0">
                  <CheckboxField
                    v-if="ctx.has_other_queues"
                    v-model="form.moveTip"
                    :label="`ย้ายทิป ${formatBaht(Number(ctx.tip_unpaid))} ไปหมอคนใหม่ด้วย (คนเดิมมีคิวอื่นในบิลนี้)`"
                  />
                  <p v-else class="m-0 text-sm text-muted-foreground">ทิป {{ formatBaht(Number(ctx.tip_unpaid)) }} จะย้ายไปหมอคนใหม่</p>
                </template>
              </template>
            </template>
          </template>

          <template v-else-if="tab === 'service'">
            <Alert v-if="ctx.period_locked" variant="warning"><AlertDescription>งวดบัญชีของเดือนนี้ปิดแล้ว แก้ไม่ได้</AlertDescription></Alert>
            <Alert v-else-if="ctx.handover" variant="warning"><AlertDescription>คิวนี้มีการเปลี่ยนหมอกลางคัน ยังแก้บริการไม่ได้</AlertDescription></Alert>
            <Alert v-else-if="ctx.refunded" variant="warning"><AlertDescription>บิลนี้มีการคืนเงินแล้ว แก้บริการไม่ได้</AlertDescription></Alert>
            <Alert v-else-if="servicesError" variant="destructive"><AlertDescription>{{ servicesError }}</AlertDescription></Alert>
            <p v-else-if="!services" class="m-0 text-sm text-muted-foreground">กำลังโหลด…</p>
            <p v-else-if="!services.options.length" class="m-0 text-sm text-muted-foreground">ไม่มีบริการอื่นให้เลือกสำหรับวันที่นวด</p>
            <template v-else>
              <SelectField v-model="optionId" label="เปลี่ยนเป็นบริการ" :items="serviceItems" placeholder="เลือกบริการ" content-class="max-h-60" />
              <p class="m-0 text-sm text-muted-foreground">ใช้ราคาของวันที่นวด · ถ้ามีบิลแล้ว บิลเดิมจะถูกยกเลิกและออกเลขใหม่ · ค่าแรงเปลี่ยนตามบริการ</p>
              <template v-if="paidChange !== 0">
                <Alert variant="warning">
                  <AlertDescription>
                    {{ paidChange > 0 ? 'ต้องเก็บเงินลูกค้าเพิ่ม' : 'ต้องคืนเงินลูกค้า' }} {{ formatBaht(Math.abs(paidChange)) }}
                  </AlertDescription>
                </Alert>
                <CheckboxField v-model="moneyConfirmed" :label="paidChange > 0 ? 'เก็บเงินเพิ่มแล้ว' : 'คืนเงินแล้ว'" />
              </template>
            </template>
          </template>

          <template v-else>
            <Alert v-if="ctx.refunded" variant="warning"><AlertDescription>บิลนี้มีการคืนเงินแล้ว แก้วิธีรับเงินไม่ได้</AlertDescription></Alert>
            <p v-else-if="!ctx.payments.length" class="m-0 text-sm text-muted-foreground">คิวนี้ยังไม่มีการรับเงินที่แก้ได้</p>
            <template v-else>
              <p class="m-0 text-sm text-muted-foreground">วิธีรับเงินเป็นของทั้งบิล มีผลกับทุกคิวในบิลนี้ · วิธีรับของทิปไม่เปลี่ยน</p>
              <SelectField v-if="ctx.payments.length > 1" v-model="paymentId" label="รายการที่จะแก้" :items="paymentItems" />
              <p v-else-if="payment" class="m-0 text-[15px] text-heading">
                ตอนนี้: {{ methodLabel[payment.method] }} <span class="num">{{ formatBaht(Number(payment.amount)) }}</span>
              </p>
              <Alert v-if="payment?.period_locked" variant="warning"><AlertDescription>งวดบัญชีของเดือนนี้ปิดแล้ว แก้ไม่ได้</AlertDescription></Alert>
              <template v-else>
                <div class="grid gap-1.5">
                  <span class="text-sm font-medium text-heading">เปลี่ยนเป็น</span>
                  <SegmentedControl v-model="method" :items="methodItems" label="เปลี่ยนเป็น" />
                </div>
                <template v-if="needsSlip">
                  <div v-if="slipId" class="flex items-center justify-between gap-3 rounded-lg bg-success-soft px-4 py-2 text-[15px] text-success-ink">
                    <span class="flex items-center gap-2"><CircleCheck class="size-5" /> แนบสลิปแล้ว {{ slipCount }} รูป</span>
                    <Button type="button" size="sm" variant="ghost" :disabled="uploading" @click="clearSlips">ลบแล้วแนบใหม่</Button>
                  </div>
                  <p v-if="uploading" class="m-0 text-sm text-muted-foreground">กำลังอัปโหลด…</p>
                  <p v-else-if="slipId && slipCount < MAX_SLIPS" class="m-0 text-sm text-muted-foreground">มีสลิปอีกใบ แนบเพิ่มได้</p>
                  <ImagePicker v-if="slipCount < MAX_SLIPS" multiple :disabled="uploading" @change="onSlipSelected" />
                </template>
              </template>
            </template>
          </template>

          <TextareaField v-model="reason" label="เหตุผลที่แก้" hint="บังคับ อย่างน้อย 3 ตัวอักษร" rows="2" />
          <Alert v-if="message" :variant="message.type === 'error' ? 'destructive' : 'default'">
            <AlertDescription>{{ message.text }}</AlertDescription>
          </Alert>

          <div v-if="ctx.history.length" class="grid gap-1.5 border-t border-border pt-3">
            <h3 class="m-0 text-sm font-semibold text-heading">ประวัติการแก้ไข</h3>
            <p v-for="(h, n) in ctx.history" :key="n" class="m-0 text-sm break-words text-muted-foreground">
              {{ h.kind === 'THERAPIST' ? 'หมอ' : h.kind === 'SERVICE' ? 'บริการ' : 'วิธีรับเงิน' }}: {{ h.from }} → {{ h.to }}
              · {{ new Date(h.at).toLocaleDateString('th-TH', { day: 'numeric', month: 'short', timeZone: 'Asia/Bangkok' }) }} {{ bangkokTime(h.at) }} น.
              · {{ h.by ?? '-' }} · {{ h.reason }}
            </p>
          </div>
        </template>
      </div>

      <DialogFooter class="gap-2">
        <Button variant="outline" @click="emit('close')">ปิด</Button>
        <Button :disabled="saving || uploading || !canSave" @click="save">
          {{ saving ? 'กำลังบันทึก…' : 'บันทึกการแก้ไข' }}
        </Button>
      </DialogFooter>
    </DialogContent>
  </Dialog>
</template>
