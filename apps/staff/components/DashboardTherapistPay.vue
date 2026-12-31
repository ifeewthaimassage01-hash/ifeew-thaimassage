<script setup lang="ts">
// ค่าแรงหมอของวันที่เลือกบนแดชบอร์ด (OWNER): ตัวกรองสาขา
//   รวม = ค่าแรง + ประกันมือ + ทิป + ค่าน้ำมันหมอวิ่ง (ไม่แสดงรายการปรับ) · ทิปแสดงเฉพาะเมื่อมียอด
//   ช่องละคน (grid แบบเดียวกับเตียงและอุปกรณ์): ชื่อ · ยอดรวมตัวใหญ่ · งาน/ค่าแรง/ประกันมือ/ทิป เฉพาะที่มี
//   ข้อมูลจาก therapist_work_summary (migration 073/075)
import { ChevronRight } from '@lucide/vue'
import { bangkokDateLong, bangkokIso, bangkokToday, formatBaht, tipMethodText, type TherapistSummaryRow } from '@ifeew/shared'

const props = defineProps<{ branchId: string; day?: string; tick?: number }>() // day ว่าง = วันนี้
const supabase = useSupabaseClient()
const { company, branches } = useAccess()

const branch = ref<string | null>(null) // null = ทุกสาขา
const rows = ref<TherapistSummaryRow[] | null>(null)
const error = ref<string | null>(null)
// ค่าน้ำมันไม่อยู่ในสรุปค่าแรง: รวมจากงานที่เสร็จ (แบบเดียวกับหน้าต่างรายละเอียด) · key เดียวกับ rowKey
const fuel = ref<Record<string, number>>({})

let seq = 0
async function load() {
  if (!company.value) return
  const s = ++seq
  const date = props.day || bangkokToday()
  try {
    const res = await must(supabase.rpc('therapist_work_summary', {
      p_company_id: company.value.company_id, p_branch_id: branch.value, p_from: date, p_to: date,
    }))
    const list = res as unknown as TherapistSummaryRow[]
    const sums: Record<string, number> = {}
    if (list.some((r) => !r.employee_id || r.kind === 'WALK_IN')) {
      const targets = branches.value.filter((b) => !branch.value || b.branch_id === branch.value)
      for (const j of await fetchDoneJobs(supabase, targets, date, date)) {
        const key = j.employeeId ?? `walk-${j.therapist}`
        if (j.fuel) sums[key] = (sums[key] ?? 0) + j.fuel
      }
    }
    if (s === seq) {
      fuel.value = sums
      rows.value = list
      error.value = null
    }
  } catch (e) {
    if (s === seq) error.value = errorText(e, 'โหลดค่าแรงหมอไม่สำเร็จ')
  }
}
watch([branch, () => company.value?.company_id], load, { immediate: true })
// เปลี่ยนวัน: ล้างยอดเดิมก่อน ไม่ให้ยอดของวันอื่นค้างใต้หัวข้อใหม่
watch(() => props.day, () => { rows.value = null; load() })
watch(() => props.tick, load) // realtime จากแดชบอร์ด
useLiveInterval(load, 60_000)

const n = (v: unknown) => Number(v) || 0
const rowKey = (r: TherapistSummaryRow) => r.employee_id ?? `walk-${r.nickname}`
const fuelOf = (r: TherapistSummaryRow) => fuel.value[rowKey(r)] ?? 0
const pay = (r: TherapistSummaryRow) => n(r.fee_estimate) + n(r.guarantee) + n(r.tips) + fuelOf(r)

const branchItems = computed(() => [{ value: null, title: 'ทุกสาขา' }, ...branches.value.map((b) => ({ value: b.branch_id, title: b.name }))])

// เรียงตามรวม (ไม่นับรายการปรับ) มากไปน้อย
const shown = computed(() =>
  (rows.value ?? [])
    .filter((r) => pay(r) > 0 || n(r.services) > 0)
    .sort((a, b) => pay(b) - pay(a) || a.nickname.localeCompare(b.nickname, 'th')),
)
const totals = computed(() => ({
  services: shown.value.reduce((s, r) => s + n(r.services), 0),
  fee: shown.value.reduce((s, r) => s + n(r.fee_estimate), 0),
  guarantee: shown.value.reduce((s, r) => s + n(r.guarantee), 0),
  tips: shown.value.reduce((s, r) => s + n(r.tips), 0),
  pay: shown.value.reduce((s, r) => s + pay(r), 0),
}))
// กดการ์ด = เปิดรายละเอียดของหมอคนนั้นในวันที่เลือก
const picked = ref<TherapistSummaryRow | null>(null)
const open = ref(false)
function show(r: TherapistSummaryRow) {
  picked.value = r
  open.value = true
}
const dayLabel = computed(() => (props.day ? ` ${bangkokDateLong(bangkokIso(props.day, '12:00'))}` : 'วันนี้'))
const emptyText = computed(() => (props.day ? 'ไม่มีหมอทำงานในวันที่เลือก' : 'วันนี้ยังไม่มีหมอทำงาน'))

// มือถือ: แสดงเฉพาะยอดที่มี (งานแสดงเสมอ)
function mobileParts(r: TherapistSummaryRow) {
  const out: Array<{ label: string; value: string }> = [{ label: 'งาน', value: String(n(r.services)) }]
  if (n(r.fee_estimate)) out.push({ label: 'ค่าแรง', value: formatBaht(n(r.fee_estimate)) })
  if (n(r.guarantee)) out.push({ label: 'ประกันมือ', value: formatBaht(n(r.guarantee)) })
  if (n(r.tips)) out.push({ label: 'ทิป', value: formatBaht(n(r.tips)) })
  if (fuelOf(r)) out.push({ label: 'ค่าน้ำมัน', value: formatBaht(fuelOf(r)) })
  return out
}
</script>

<template>
  <section class="rounded-xl border border-border bg-card shadow-soft" aria-labelledby="pay-h">
    <!-- หัว: คำตอบก่อน (ยอดรวมของวันตัวใหญ่) แล้วจึงตัวกรอง -->
    <div class="flex flex-wrap items-end justify-between gap-4 border-b border-border p-4 sm:px-5">
      <div class="grid gap-1">
        <h2 id="pay-h" class="m-0 text-[15px] font-semibold text-muted-foreground">หมอได้รับ{{ dayLabel }}</h2>
        <p v-if="rows" class="num m-0 text-3xl leading-none font-semibold text-heading" aria-live="polite">{{ formatBaht(totals.pay) }}</p>
        <Skeleton v-else class="h-8 w-28" />
        <p v-if="shown.length" class="m-0 text-sm text-muted-foreground">
          รวมทิปและค่าน้ำมัน ·
          <span class="num">{{ shown.length }}</span> คน ทำ <span class="num">{{ totals.services }}</span> งาน
        </p>
      </div>
      <!-- สาขาเดียว = ไม่ต้องมีตัวเลือกสาขา (ประหยัดแถวบนมือถือ) -->
      <SelectField v-if="branches.length > 1" v-model="branch" :items="branchItems" aria-label="สาขา" class="w-full sm:w-44" />
    </div>

    <p v-if="error" class="m-0 p-5 text-sm text-danger-ink">{{ error }}</p>
    <div v-else-if="!rows" class="grid gap-2 p-5"><Skeleton v-for="i in 3" :key="i" class="h-9" /></div>
    <p v-else-if="!shown.length" class="m-0 px-4 py-8 text-center text-sm text-muted-foreground">{{ emptyText }}</p>
    <!-- ช่องละคน แบบเดียวกับเตียงและอุปกรณ์ (มือถือ 2 ช่อง · จอใหญ่ตามความกว้าง) · เรียงตามค่าแรง -->
    <ul v-else class="m-0 grid list-none grid-cols-[repeat(auto-fill,minmax(min(8.25rem,100%),1fr))] gap-2 p-3 sm:p-4">
      <li
        v-for="r in shown"
        :key="rowKey(r)"
        class="relative grid content-start gap-1 rounded-lg border px-2.5 py-2 transition-colors hover:border-brand-accent"
        :class="r.kind === 'WALK_IN' ? 'border-dashed border-brand-accent/60 bg-card' : 'border-border bg-muted/40'"
      >
        <span class="flex items-center gap-1.5">
          <span
            class="grid size-5 shrink-0 place-items-center rounded-full text-xs font-semibold"
            :class="r.kind === 'WALK_IN' ? 'border border-dashed border-brand-accent text-brand-accent' : 'bg-card text-heading'"
            aria-hidden="true"
          >{{ r.nickname.slice(0, 1) }}</span>
          <span class="min-w-0 truncate text-[13px] font-semibold text-heading">{{ r.nickname }}</span>
          <span v-if="r.kind === 'WALK_IN'" class="ml-auto shrink-0 text-xs text-brand-accent">วิ่ง</span>
        </span>
        <span class="num text-lg leading-tight font-semibold text-heading">{{ formatBaht(pay(r)) }}</span>
        <dl class="m-0 grid text-xs leading-5">
          <div v-for="m in mobileParts(r)" :key="m.label" class="flex justify-between gap-2">
            <dt class="text-muted-foreground">{{ m.label }}</dt><dd class="num m-0 text-foreground">{{ m.value }}</dd>
          </div>
        </dl>
        <p v-if="tipMethodText(r)" class="m-0 text-xs text-muted-foreground">ทิป: {{ tipMethodText(r) }}</p>
        <button
          type="button"
          class="absolute inset-0 cursor-pointer rounded-lg border-0 bg-transparent focus-visible:ring-3 focus-visible:ring-ring/50 focus-visible:outline-none"
          :aria-label="`ดูรายละเอียดของ ${r.nickname}`"
          @click="show(r)"
        />
      </li>
    </ul>
    <NuxtLink
      to="/reports/therapists"
      class="flex items-center justify-between gap-2 rounded-b-xl border-t border-border px-4 py-3 text-sm font-medium text-primary no-underline transition-colors hover:bg-muted focus-visible:ring-3 focus-visible:ring-ring/50 focus-visible:outline-none sm:px-5"
    >
      ดูค่าแรงย้อนหลัง <ChevronRight class="size-4" aria-hidden="true" />
    </NuxtLink>
    <TherapistDayDialog
      v-if="picked && company"
      v-model:open="open"
      :company-id="company.company_id"
      :branch-id="branch"
      :date="day || bangkokToday()"
      :person-key="rowKey(picked)"
      :name="picked.nickname"
    />
  </section>
</template>
