<script setup lang="ts">
// สรุปแยกตามหมอของวัน/สัปดาห์ที่เลือก: ช่องละคนแบบเดียวกับค่าแรงหมอบนแดชบอร์ด
//   กดช่อง = หน้าต่างรายละเอียด (เรียกตัวเองด้วย only): ทีละงาน (ราคา · ค่าแรง) + ประกันมือ / รายการปรับ / ทิป / ค่าน้ำมัน
// หมอประจำ: ค่าแรงรายงานจาก therapist_pay_daily · หมอวิ่ง (ไม่มีบัญชี): มีเฉพาะยอดรวมค่าแรง
import { addDays, bangkokDateLong, bangkokIso, bangkokTime, formatBaht, type TherapistPayDay, type TherapistSummaryRow } from '@ifeew/shared'

const props = defineProps<{ companyId: string; branchId: string | null; from: string; to: string; jobs: DoneJob[]; only?: string; embedded?: boolean }>() // only = แสดงหมอคนเดียว (ในหน้าต่างรายละเอียด) · embedded = ช่องหมออยู่ในการ์ดของหน้าอื่น
const supabase = useSupabaseClient()

type Line = { key: string; date: string; time: string; service: string; price: number | null; fee: number | null; note: string }
type Person = {
  key: string; name: string; freelance: boolean; lines: Line[]; sales: number
  fee: number; guarantee: number; adjustments: number; tipsCash: number; tipsTransfer: number; fuel: number; total: number
}
const people = ref<Person[] | null>(null)
const error = ref<string | null>(null)

let seq = 0
async function load() {
  const s = ++seq
  people.value = null
  error.value = null
  const { companyId, branchId, from, to, jobs } = props
  try {
    const args = { p_company_id: companyId, p_branch_id: branchId!, p_from: from, p_to: to }
    const summary = (await must(supabase.rpc('therapist_work_summary', args))) as unknown as TherapistSummaryRow[]
    const active = summary.filter((r) => (Number(r.services) > 0 || Number(r.pay_total) !== 0)
      && (!props.only || (r.employee_id ?? `walk-${r.nickname}`) === props.only))
    const list = await Promise.all(active.map(async (r): Promise<Person> => {
      const own = jobs.filter((j) => (r.employee_id ? j.employeeId === r.employee_id : !j.employeeId && j.therapist === r.nickname))
      let lines: Line[]
      if (r.employee_id) {
        const days = (await must(supabase.rpc('therapist_pay_daily', { ...args, p_employee_id: r.employee_id }))) as unknown as TherapistPayDay[]
        const unused = [...own]
        lines = [...days].reverse().flatMap((d) => d.jobs.map((job, i): Line => {
          // จับคู่ราคาจากกระดานคิว: วันเดียวกัน บริการเดียวกัน เวลาเริ่มตรงกันก่อน
          const same = (u: DoneJob) => u.date === d.date && u.service === job.service_name
          let at = unused.findIndex((u) => same(u) && !!u.startedAt && bangkokTime(u.startedAt).startsWith(job.time ?? '-'))
          if (at < 0) at = unused.findIndex(same)
          const match = at < 0 ? undefined : unused.splice(at, 1)[0]
          return {
            key: `${d.date}-${i}`, date: d.date, time: job.time ?? '', service: job.service_name,
            price: match?.price ?? null, fee: Number(job.fee),
            note: [job.method, job.handover ? 'เปลี่ยนหมอ' : ''].filter(Boolean).join(' · '),
          }
        }))
      } else {
        lines = [...own]
          .sort((a, b) => (a.startedAt ?? a.date).localeCompare(b.startedAt ?? b.date))
          .map((j): Line => ({
            key: j.id, date: j.date, time: j.startedAt ? bangkokTime(j.startedAt) : '', service: j.service, price: j.price,
            fee: own.length === 1 ? Number(r.fee_estimate) : null, note: j.method,
          }))
      }
      const fuel = own.reduce((sum, j) => sum + j.fuel, 0)
      const tipsTransfer = Number(r.tips_transfer ?? 0)
      return {
        key: r.employee_id ?? `walk-${r.nickname}`, name: r.nickname, freelance: !r.employee_id || r.kind === 'WALK_IN',
        lines, sales: own.reduce((sum, j) => sum + j.price, 0),
        fee: Number(r.fee_estimate), guarantee: Number(r.guarantee), adjustments: Number(r.adjustments),
        tipsCash: Number(r.tips) - tipsTransfer, tipsTransfer, fuel,
        total: Number(r.fee_estimate) + Number(r.guarantee) + Number(r.adjustments) + Number(r.tips) + fuel,
      }
    }))
    if (s === seq) people.value = list.sort((a, b) => b.total - a.total)
  } catch (e) {
    if (s === seq) error.value = errorText(e, 'โหลดสรุปแยกตามหมอไม่สำเร็จ')
  }
}
watch(() => [props.companyId, props.branchId, props.from, props.to, props.jobs], load, { immediate: true })

const manyDays = computed(() => addDays(props.from, 1) <= props.to)
const extras = (p: Person) => ([
  ['ค่าแรง', p.fee], ['ประกันมือ', p.guarantee], ['รายการปรับ', p.adjustments],
  ['ทิป (เงินสด)', p.tipsCash], ['ทิป (โอน)', p.tipsTransfer], ['ค่าน้ำมัน', p.fuel],
] as Array<[string, number]>).filter(([label, value]) => value !== 0 || label === 'ค่าแรง')

// ช่องย่อ: ทิปรวมเป็นบรรทัดเดียว
const tileParts = (p: Person) => [
  { label: 'งาน', value: String(p.lines.length) },
  ...([
    ['ค่าแรง', p.fee], ['ประกันมือ', p.guarantee], ['รายการปรับ', p.adjustments],
    ['ทิป', p.tipsCash + p.tipsTransfer], ['ค่าน้ำมัน', p.fuel],
  ] as Array<[string, number]>).filter(([, value]) => value !== 0).map(([label, value]) => ({ label, value: formatBaht(value) })),
]

const picked = ref<Person | null>(null)
const open = ref(false)
function show(p: Person) {
  picked.value = p
  open.value = true
}
const day = (iso: string) => bangkokDateLong(bangkokIso(iso, '12:00'))
const rangeLabel = computed(() => (manyDays.value ? `${day(props.from)} – ${day(props.to)}` : day(props.from)))
</script>

<template>
  <section class="max-w-xl" :class="embedded && !only && 'mt-4 border-t border-border pt-4'" aria-label="สรุปแยกตามหมอ">
    <h2 v-if="!only && !embedded" class="mt-0 mb-3 text-lg font-semibold text-heading">แยกตามหมอ</h2>
    <Alert v-if="error" variant="destructive"><AlertDescription>{{ error }}</AlertDescription></Alert>
    <LoadingBar v-else-if="!people" />
    <p v-else-if="!people.length" class="m-0 text-sm text-muted-foreground">ไม่มีงานของหมอในช่วงนี้</p>
    <template v-else-if="!only">
      <ul
        class="m-0 grid list-none grid-cols-[repeat(auto-fill,minmax(min(8.25rem,100%),1fr))] gap-2.5 p-0"
        :class="!embedded && 'rounded-xl border border-border bg-card p-4 shadow-soft sm:p-5'"
      >
        <li
          v-for="p in people"
          :key="p.key"
          class="relative grid content-start gap-2 rounded-lg border p-3 transition-colors hover:border-brand-accent"
          :class="p.freelance ? 'border-dashed border-brand-accent/60 bg-card' : 'border-border bg-muted/40'"
        >
          <span class="flex items-center gap-2">
            <span
              class="grid size-7 shrink-0 place-items-center rounded-full text-sm font-semibold"
              :class="p.freelance ? 'border border-dashed border-brand-accent text-brand-accent' : 'bg-card text-heading'"
              aria-hidden="true"
            >{{ p.name.slice(0, 1) }}</span>
            <span class="min-w-0">
              <span class="block truncate text-sm font-semibold text-heading">{{ p.name }}</span>
              <span v-if="p.freelance" class="block text-xs text-brand-accent">หมอวิ่ง</span>
            </span>
          </span>
          <span class="num text-2xl leading-tight font-semibold text-heading">{{ formatBaht(p.total) }}</span>
          <dl class="m-0 grid gap-0.5 text-[13px]">
            <div v-for="m in tileParts(p)" :key="m.label" class="flex justify-between gap-2">
              <dt class="text-muted-foreground">{{ m.label }}</dt><dd class="num m-0 text-foreground">{{ m.value }}</dd>
            </div>
          </dl>
          <button
            type="button"
            class="absolute inset-0 cursor-pointer rounded-lg border-0 bg-transparent focus-visible:ring-3 focus-visible:ring-ring/50 focus-visible:outline-none"
            :aria-label="`ดูรายละเอียดของ ${p.name}`"
            @click="show(p)"
          />
        </li>
      </ul>
      <Dialog v-model:open="open">
        <DialogContent class="max-h-[90dvh] grid-rows-[auto_minmax(0,1fr)] sm:max-w-lg">
          <DialogHeader>
            <DialogTitle>{{ picked?.name }}</DialogTitle>
            <DialogDescription>{{ rangeLabel }}</DialogDescription>
          </DialogHeader>
          <div class="-mx-6 overflow-y-auto px-6">
            <FinanceTherapists v-if="picked" v-bind="props" :only="picked.key" />
          </div>
        </DialogContent>
      </Dialog>
    </template>
    <div v-else class="grid gap-3">
      <SectionCard v-for="p in people" :key="p.key" flush>
        <div class="flex items-start justify-between gap-3 border-b border-border px-4 py-3 sm:px-5">
          <div class="min-w-0">
            <p class="m-0 text-base font-semibold text-heading">{{ p.name }} <Badge v-if="p.freelance" variant="pending">หมอวิ่ง</Badge></p>
            <p class="m-0 text-sm text-muted-foreground"><span class="num">{{ p.lines.length }}</span> งาน · ยอดบริการ <span class="num">{{ formatBaht(p.sales) }}</span></p>
          </div>
          <div class="shrink-0 text-right">
            <p class="m-0 text-[13px] text-muted-foreground">จ่ายหมอ</p>
            <p class="num m-0 text-lg font-semibold text-heading">{{ formatBaht(p.total) }}</p>
          </div>
        </div>
        <ul class="m-0 grid list-none divide-y divide-border p-0">
          <li v-for="l in p.lines" :key="l.key" class="flex items-start justify-between gap-3 px-4 py-2.5 text-sm sm:px-5">
            <div class="min-w-0">
              <p class="m-0 text-heading">{{ l.service }}</p>
              <p class="m-0 text-[13px] text-muted-foreground">
                <template v-if="manyDays">{{ bangkokDateLong(bangkokIso(l.date, '12:00')) }} · </template><span class="num">{{ l.time }}</span><template v-if="l.note"> · {{ l.note }}</template>
              </p>
            </div>
            <div class="shrink-0 text-right">
              <p v-if="l.price !== null" class="m-0 text-muted-foreground">ราคา <span class="num">{{ formatBaht(l.price) }}</span></p>
              <p v-if="l.fee !== null" class="m-0 font-semibold text-heading">ค่าแรง <span class="num">{{ formatBaht(l.fee) }}</span></p>
            </div>
          </li>
        </ul>
        <dl class="m-0 grid gap-1 border-t border-border bg-muted/60 px-4 py-3 text-sm sm:px-5">
          <div v-for="[label, value] in extras(p)" :key="label" class="flex justify-between gap-3">
            <dt class="text-muted-foreground">{{ label }}</dt>
            <dd class="num m-0 text-heading">{{ formatBaht(value) }}</dd>
          </div>
        </dl>
      </SectionCard>
    </div>
  </section>
</template>
