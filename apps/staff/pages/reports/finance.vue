<script setup lang="ts">
// OWNER: รายงานการเงิน (รายวัน/สัปดาห์ = แถบเลือกวัน + งานที่เสร็จ · รายเดือน/ปี = ช่วงวันที่, รายสาขา) + รายจ่ายผิดปกติ — ส่งออก CSV
import { Download } from '@lucide/vue'
import {
  abnormalFlagLabels,
  addDays,
  bangkokDateLong,
  bangkokIso,
  bangkokTime,
  bangkokToday,
  formatBaht,
  mondayOf,
  toCsv,
  type AbnormalExpenseRow,
  type FinanceReport,
  type FinanceReportRow,
} from '@ifeew/shared'

definePageMeta({ ownerOnly: true })

const supabase = useSupabaseClient()
const { company, branches } = useAccess()

const tab = ref<'finance' | 'abnormal'>('finance')
const branchId = ref<string | null>(null)
const from = ref(`${bangkokToday().slice(0, 7)}-01`)
const to = ref(bangkokToday())
const group = ref<'DAY' | 'WEEK' | 'MONTH' | 'YEAR'>('DAY')
const picked = ref(bangkokToday())
// รายวัน/สัปดาห์: ดูทีละช่วงตามที่แตะบนแถบ · รายเดือน/ปี: ใช้ตัวกรองช่วงวันที่
const byStrip = computed(() => tab.value === 'finance' && (group.value === 'DAY' || group.value === 'WEEK'))
const range = computed(() => {
  if (!byStrip.value) return { from: from.value, to: to.value }
  if (group.value === 'DAY') return { from: picked.value, to: picked.value }
  const monday = mondayOf(picked.value)
  const sunday = addDays(monday, 6)
  const today = bangkokToday()
  return { from: monday, to: sunday > today ? today : sunday }
})
const jobs = ref<DoneJob[] | null>(null)
const jobsError = ref<string | null>(null)
const report = ref<FinanceReport | null>(null)
const abnormal = ref<AbnormalExpenseRow[]>([])
const loading = ref(false)
const error = ref<string | null>(null)

const branchItems = computed(() => [{ value: null, title: 'ทุกสาขา' }, ...branches.value.map((b) => ({ value: b.branch_id, title: b.name }))])
const cols: Array<[keyof FinanceReportRow, string]> = [
  ['cash_sales', 'เงินสด'], ['transfer_sales', 'โอน'], ['qr_sales', 'QR'], ['deposit_applied', 'มัดจำที่หัก'],
  ['forfeited_deposits', 'มัดจำที่ริบ'], ['refunds', 'คืนเงิน'], ['net_revenue', 'รายรับสุทธิ'],
  ['expenses', 'รายจ่าย'], ['commission_cost', 'ค่าแรง'], ['gross_profit', 'กำไรเบื้องต้น'],
]
const totals = computed(() => {
  const t: Record<string, number> = {}
  for (const [k] of cols) t[k] = (report.value?.rows ?? []).reduce((s, r) => s + Number(r[k]), 0)
  return t
})
const profitAll = computed(() =>
  report.value
    ? totals.value.gross_profit! - Number(report.value.hq_expenses) - Number(report.value.hq_commission_adjustments)
      + Number(report.value.daily_adjustments)
    : 0,
)

// กันผลของวันก่อนหน้ามาทับ เมื่อกดเลื่อนวันเร็ว ๆ
let seq = 0
async function load() {
  if (!company.value) return
  const s = ++seq
  const { from: start, to: end } = range.value
  loading.value = true
  try {
    if (tab.value === 'finance') {
      const data = (await must(supabase.rpc('finance_report', {
        p_company_id: company.value.company_id, p_branch_id: branchId.value, p_from: start, p_to: end,
        p_group: group.value === 'WEEK' ? 'DAY' : group.value,
      }))) as unknown as FinanceReport
      if (s === seq) report.value = data
    } else {
      const data = (await must(supabase.rpc('abnormal_expenses', {
        p_company_id: company.value.company_id, p_from: start, p_to: end,
      }))) as unknown as AbnormalExpenseRow[]
      if (s === seq) abnormal.value = data
    }
    if (s === seq) error.value = null
  } catch (e) {
    if (s !== seq) return
    report.value = null
    error.value = errorText(e, 'โหลดรายงานไม่สำเร็จ')
  } finally {
    if (s === seq) loading.value = false
  }
}
watch([tab, branchId, () => range.value.from, () => range.value.to, group, () => company.value?.company_id], load, { immediate: true })

// งานที่ทำสำเร็จของช่วงที่เลือก (กระดานคิวทีละวันทีละสาขา) + ทิปของแต่ละงาน
const jobTips = computed(() => (jobs.value ?? []).reduce((sum, j) => sum + j.tipCash + j.tipTransfer, 0))
let jobSeq = 0
async function loadJobs() {
  const s = ++jobSeq
  jobs.value = null
  jobsError.value = null
  if (!byStrip.value || !branches.value.length) return
  const { from: start, to: end } = range.value
  const targets = branches.value.filter((b) => !branchId.value || b.branch_id === branchId.value)
  try {
    const all = await fetchDoneJobs(supabase, targets, start, end)
    // ทิปผูกกับ (บิลของกลุ่ม, หมอ) ไม่ผูกกับรายการ: หมอคนเดียวทำหลายรายการในกลุ่ม ให้แสดงที่รายการแรกที่เสร็จ
    const orderIds = [...new Set(all.map((j) => j.orderId))]
    const invoices = orderIds.length
      ? await must(supabase.from('invoices').select('id, service_order_id').in('service_order_id', orderIds).neq('status', 'VOID'))
      : []
    const orderOf = new Map((invoices ?? []).map((v) => [v.id, v.service_order_id]))
    const tips = orderOf.size
      ? await must(supabase.from('tips').select('invoice_id, employee_id, freelance_name, amount, method')
        .in('invoice_id', [...orderOf.keys()]).neq('status', 'VOID'))
      : []
    for (const t of tips ?? []) {
      const job = all.findLast((j) => j.orderId === orderOf.get(t.invoice_id ?? '')
        && (t.employee_id ? j.employeeId === t.employee_id : !j.employeeId && j.therapist === t.freelance_name))
      if (!job) continue
      if (t.method === 'CASH') job.tipCash += Number(t.amount)
      else job.tipTransfer += Number(t.amount)
    }
    if (s === jobSeq) jobs.value = all
  } catch (e) {
    if (s === jobSeq) jobsError.value = errorText(e, 'โหลดรายการงานไม่สำเร็จ')
  }
}
watch([byStrip, branchId, () => range.value.from, () => range.value.to, () => branches.value.length], loadJobs, { immediate: true })

function download(name: string, csv: string) {
  const url = URL.createObjectURL(new Blob([csv], { type: 'text/csv;charset=utf-8' }))
  const a = document.createElement('a')
  a.href = url
  a.download = name
  a.click()
  // รอก่อนลบ URL: ลบทันที iOS Safari อาจยังอ่านไฟล์ไม่ทัน
  setTimeout(() => URL.revokeObjectURL(url), 30_000)
}
function exportCsv() {
  if (tab.value === 'finance' && report.value) {
    download(`finance_${range.value.from}_${range.value.to}.csv`,
      toCsv([['period', 'งวด'], ['branch_name', 'สาขา'], ...cols], report.value.rows as unknown as Array<Record<string, unknown>>))
  } else {
    download(`abnormal_expenses_${from.value}_${to.value}.csv`, toCsv(
      [['occurred_on', 'วันที่'], ['branch_name', 'สาขา'], ['amount', 'จำนวนเงิน'], ['note', 'หมายเหตุ'], ['status', 'สถานะ'],
       ['recorded_by_name', 'ผู้บันทึก'], ['flags_th', 'ข้อสังเกต']],
      abnormal.value.map((r) => ({ ...r, flags_th: r.flags.map((f) => abnormalFlagLabels[f]).join(' / ') }))))
  }
}
</script>

<template>
  <div>
    <PageHeader title="รายงานการเงิน">
      <template #actions><Button variant="outline" @click="exportCsv"><Download /> ส่งออก CSV</Button></template>
    </PageHeader>

    <SegmentedControl
      v-model="tab"
      :items="[{ value: 'finance', label: 'การเงิน' }, { value: 'abnormal', label: 'รายจ่ายผิดปกติ' }]"
      label="ประเภทรายงาน"
      class="mb-4"
    />

    <FilterPanel label="ตัวกรองรายงาน">
      <FilterRow v-if="tab === 'finance'" label="สาขา">
        <SelectField v-model="branchId" :items="branchItems" aria-label="สาขา" class="w-full sm:w-64" />
      </FilterRow>
      <FilterRow v-if="!byStrip" label="ช่วงวันที่">
        <DateRangeFilter v-model:from="from" v-model:to="to" :presets="['month', 'last-month', 'year']" />
      </FilterRow>
    </FilterPanel>

    <div v-if="tab === 'finance'" class="mb-4 grid max-w-xl gap-4">
      <SegmentedControl
        v-model="group"
        :items="[{ value: 'DAY', label: 'รายวัน' }, { value: 'WEEK', label: 'รายสัปดาห์' }, { value: 'MONTH', label: 'รายเดือน' }, { value: 'YEAR', label: 'รายปี' }]"
        label="ดูเป็น"
        fill
      />
      <FinanceDateStrip v-if="group === 'DAY' || group === 'WEEK'" v-model="picked" :unit="group" />
    </div>

    <Alert v-if="error" variant="destructive" class="mb-4"><AlertDescription>{{ error }}</AlertDescription></Alert>
    <LoadingBar v-if="loading" class="mb-3" />

    <div v-if="tab === 'finance' && report" class="grid gap-6">
      <template v-if="byStrip">
        <!-- ยอดของวัน/สัปดาห์ที่เลือก -->
        <SectionCard class="max-w-xl">
          <p class="m-0 text-[15px] text-muted-foreground">ยอดรายได้สุทธิ</p>
          <p class="num m-0 text-3xl font-semibold text-heading">{{ formatBaht(totals.net_revenue ?? 0) }}</p>
          <p class="mt-2 mb-0 text-sm text-muted-foreground">กำไรเบื้องต้น <span class="num text-lg font-semibold" :class="(totals.gross_profit ?? 0) < 0 ? 'text-danger-ink' : 'text-heading'">{{ formatBaht(totals.gross_profit ?? 0) }}</span></p>
          <FinanceTherapists
            v-if="jobs && company"
            embedded
            :company-id="company.company_id"
            :branch-id="branchId"
            :from="range.from"
            :to="range.to"
            :jobs="jobs"
          />
          <dl v-if="cols.some(([k]) => k !== 'gross_profit' && k !== 'net_revenue' && totals[k])" class="mt-4 mb-0 grid grid-cols-2 gap-x-6 gap-y-2 border-t border-border pt-4 text-sm sm:grid-cols-3">
            <div v-for="[k, l] in cols.filter(([k]) => k !== 'gross_profit' && k !== 'net_revenue' && totals[k])" :key="k" class="grid content-start gap-0.5">
              <!-- ค่าแรงรวมทิปของหมอไว้ด้วย (กำไรเบื้องต้นไม่เปลี่ยน เพราะทิปไม่ใช่รายรับของร้าน) -->
              <template v-if="k === 'commission_cost' && jobTips">
                <dt class="text-[13px] text-muted-foreground">{{ l }} + ทิป</dt>
                <dd class="num m-0 font-semibold text-heading">{{ formatBaht((totals[k] ?? 0) + jobTips) }}</dd>
                <dd class="m-0 text-xs text-muted-foreground">ทิป <span class="num">{{ formatBaht(jobTips) }}</span></dd>
              </template>
              <template v-else>
                <dt class="text-[13px] text-muted-foreground">{{ l }}</dt>
                <dd class="num m-0 font-semibold text-heading">{{ formatBaht(totals[k] ?? 0) }}</dd>
              </template>
            </div>
          </dl>
        </SectionCard>

        <section class="max-w-xl" aria-label="งานที่ทำสำเร็จ">
          <Alert v-if="jobsError" variant="destructive"><AlertDescription>{{ jobsError }}</AlertDescription></Alert>
          <LoadingBar v-else-if="!jobs" />
          <template v-else>
            <h2 class="mt-0 mb-3 text-lg font-semibold text-heading"><span class="num">{{ jobs.length }}</span> งานที่ทำสำเร็จ<span v-if="jobTips" class="text-sm font-normal text-muted-foreground"> · ทิปรวม <span class="num">{{ formatBaht(jobTips) }}</span></span></h2>
            <SectionCard v-if="jobs.length" flush>
              <ul class="m-0 grid list-none divide-y divide-border p-0">
                <li v-for="j in jobs" :key="j.id" class="flex items-start justify-between gap-3 px-4 py-3 sm:px-5">
                  <div class="min-w-0">
                    <p class="m-0 font-medium text-heading">{{ j.service }}</p>
                    <p class="m-0 text-sm text-muted-foreground">
                      <template v-if="group === 'WEEK'">{{ bangkokDateLong(bangkokIso(j.date, '12:00')) }} · </template>
                      <span v-if="j.at" class="num">{{ bangkokTime(j.at) }} · </span>คิว <span class="num">{{ j.queue }}</span> · {{ j.therapist }}<template v-if="!branchId && branches.length > 1"> · {{ j.branch }}</template>
                    </p>
                  </div>
                  <div class="shrink-0 text-right">
                    <p class="num m-0 font-semibold text-heading">{{ formatBaht(j.price) }}</p>
                    <p v-if="j.tipCash" class="m-0 text-sm font-medium text-heading">ทิป <span class="num">{{ formatBaht(j.tipCash) }}</span> เงินสด</p>
                    <p v-if="j.tipTransfer" class="m-0 text-sm font-medium text-heading">ทิป <span class="num">{{ formatBaht(j.tipTransfer) }}</span> โอน</p>
                  </div>
                </li>
              </ul>
            </SectionCard>
          </template>
        </section>
      </template>

      <SectionCard v-else flush>
        <!-- งวดละรายการ: หัว = งวด + สาขา | กำไรเบื้องต้น · ด้านล่าง = ตัวเลขย่อย (ซ่อนช่องที่เป็น 0) -->
        <p v-if="!report.rows.length" class="m-0 px-4 py-10 text-center text-sm text-muted-foreground">ไม่มีข้อมูลในช่วงนี้</p>
        <ul v-else class="m-0 grid list-none divide-y divide-border p-0">
          <li v-for="r in report.rows" :key="r.period + r.branch_id" class="grid gap-3 px-4 py-4 sm:px-5">
            <div class="flex flex-wrap items-baseline justify-between gap-x-4 gap-y-1">
              <p class="m-0"><span class="num font-semibold text-heading">{{ r.period }}</span> <span class="text-sm text-muted-foreground">{{ r.branch_name }}</span></p>
              <p class="m-0 text-sm text-muted-foreground">กำไรเบื้องต้น <span class="num text-lg font-semibold" :class="Number(r.gross_profit) < 0 ? 'text-danger-ink' : 'text-heading'">{{ formatBaht(Number(r.gross_profit)) }}</span></p>
            </div>
            <dl class="m-0 grid grid-cols-2 gap-x-6 gap-y-2 text-sm sm:grid-cols-3 lg:grid-cols-5">
              <div v-for="[k, l] in cols.filter(([k]) => k !== 'gross_profit' && (Number(r[k]) || k === 'net_revenue'))" :key="k" class="grid gap-0.5">
                <dt class="text-[13px] text-muted-foreground">{{ l }}</dt>
                <dd class="num m-0" :class="k === 'net_revenue' ? 'font-semibold text-heading' : 'text-foreground'">{{ formatBaht(Number(r[k])) }}</dd>
              </div>
            </dl>
          </li>
          <!-- รวมทั้งช่วง -->
          <li class="grid gap-3 bg-muted/60 px-4 py-4 sm:px-5">
            <div class="flex flex-wrap items-baseline justify-between gap-x-4 gap-y-1">
              <p class="m-0 font-semibold text-heading">รวม</p>
              <p class="m-0 text-sm text-muted-foreground">กำไรเบื้องต้น <span class="num text-lg font-semibold" :class="(totals.gross_profit ?? 0) < 0 ? 'text-danger-ink' : 'text-heading'">{{ formatBaht(totals.gross_profit ?? 0) }}</span></p>
            </div>
            <dl class="m-0 grid grid-cols-2 gap-x-6 gap-y-2 text-sm sm:grid-cols-3 lg:grid-cols-5">
              <div v-for="[k, l] in cols.filter(([k]) => k !== 'gross_profit' && ((totals[k] ?? 0) || k === 'net_revenue'))" :key="k" class="grid gap-0.5">
                <dt class="text-[13px] text-muted-foreground">{{ l }}</dt>
                <dd class="num m-0 font-semibold text-heading">{{ formatBaht(totals[k] ?? 0) }}</dd>
              </div>
            </dl>
          </li>
        </ul>
      </SectionCard>

      <SectionCard title="สรุปกำไร" class="max-w-xl">
        <dl class="m-0 grid gap-2 text-[15px]">
          <div class="flex justify-between gap-3"><dt class="text-muted-foreground">กำไรเบื้องต้นของสาขา</dt><dd class="num m-0">{{ formatBaht(totals.gross_profit ?? 0) }}</dd></div>
          <template v-if="!branchId">
            <div class="flex justify-between gap-3"><dt class="text-muted-foreground">รายจ่ายสำนักงานใหญ่</dt><dd class="num m-0">−{{ formatBaht(Number(report.hq_expenses)) }}</dd></div>
            <div class="flex justify-between gap-3"><dt class="text-muted-foreground">ปรับค่าแรง (ไม่ระบุสาขา)</dt><dd class="num m-0">−{{ formatBaht(Number(report.hq_commission_adjustments)) }}</dd></div>
          </template>
          <div class="flex justify-between gap-3"><dt class="text-muted-foreground">ยอดปรับปรุงจากการปิดยอดรายวัน</dt><dd class="num m-0">{{ formatBaht(Number(report.daily_adjustments)) }}</dd></div>
          <div class="flex justify-between gap-3 border-t border-border pt-3"><dt class="font-semibold text-heading">กำไรเบื้องต้นรวม</dt><dd class="num m-0 text-lg font-semibold text-heading">{{ formatBaht(profitAll) }}</dd></div>
          <div class="flex justify-between gap-3"><dt class="text-muted-foreground">ยอดค้างชำระตอนนี้</dt><dd class="num m-0">{{ formatBaht(Number(report.outstanding)) }}</dd></div>
        </dl>
      </SectionCard>
    </div>

    <template v-else-if="tab === 'abnormal'">
      <EmptyState v-if="!loading && !abnormal.length" title="ไม่พบรายจ่ายผิดปกติในช่วงนี้" />
      <SectionCard v-else-if="abnormal.length" flush>
        <ul class="m-0 grid list-none p-0">
          <li v-for="r in abnormal" :key="r.expense_id" class="flex flex-wrap items-start justify-between gap-3 border-b border-border px-5 py-3.5 last:border-0">
            <div class="min-w-0">
              <p class="m-0 font-medium text-heading" :class="{ 'line-through': r.status === 'VOID' }"><span class="num">{{ formatBaht(Number(r.amount)) }}</span> · {{ r.note }}</p>
              <p class="m-0 text-sm text-muted-foreground"><span class="num">{{ r.occurred_on }}</span> · {{ r.branch_name }} · {{ r.recorded_by_name ?? '—' }}</p>
            </div>
            <div class="flex flex-wrap gap-1.5">
              <Badge v-for="f in r.flags" :key="f" variant="pending">{{ abnormalFlagLabels[f] }}</Badge>
            </div>
          </li>
        </ul>
      </SectionCard>
    </template>
  </div>
</template>
