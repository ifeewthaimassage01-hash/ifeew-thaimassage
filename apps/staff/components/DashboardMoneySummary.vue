<script setup lang="ts">
// สรุปการเงินของสาขา (OWNER) 4 ช่อง: รายได้ · ค่าแรงหมอรายคน · ค่าใช้จ่าย · ยอดสุทธิ
// ยอดจาก RPC branch_money_summary (สูตรเดียวกับหน้ารายงานการเงิน) · รายคนจาก therapist_work_summary
// ทิปเป็นเงินของหมอ: รวมให้ในยอดรายคน แต่ไม่นับในรายได้และยอดสุทธิ
import { HandCoins, ReceiptText, TrendingUp, Wallet } from '@lucide/vue'
import { bangkokDateLong, bangkokIso, bangkokToday, formatBaht, type ExpenseRow, type FinanceReport, type TherapistSummaryRow } from '@ifeew/shared'

interface MoneySummary {
  revenue: number
  expenses: number
  freelance_fuel: number
  freelance_fee: number
  commission: number
  total_expenses: number
  net: number
  customers: { total: number; REGULAR: number; FREELANCE: number; WALK_IN: number }
}

const props = defineProps<{ branchId: string; tick?: number }>()
const supabase = useSupabaseClient()
const { company, branches } = useAccess()

// วันที่เลือกดู: ค่าว่าง = วันนี้ (ข้ามเที่ยงคืนแล้วเลื่อนตามเอง)
const chosen = defineModel<string>({ default: '' })
const day = computed({
  get: () => chosen.value || bangkokToday(),
  set: (value: string) => { chosen.value = value >= bangkokToday() ? '' : value },
})
const data = ref<MoneySummary | null>(null)
const staff = ref<TherapistSummaryRow[]>([])
const received = ref({ cash: 0, transfer: 0, deposit: 0, refunds: 0, forfeited: 0 }) // รายได้แยกตามวิธีรับเงิน
const shopExpenses = ref<Array<{ id: string; note: string; amount: number }>>([]) // รายจ่ายร้านทีละรายการ
const detailOpen = ref(false)
const walkInFuel = ref<Record<string, number>>({}) // ค่าน้ำมันต่อชื่อหมอวิ่ง
const loading = ref(false)
const error = ref<string | null>(null)

let seq = 0
async function load() {
  if (!company.value) return
  const s = ++seq
  loading.value = true
  try {
    const range = { p_from: day.value, p_to: day.value }
    const [money, people, report, spent] = await Promise.all([
      must(supabase.rpc('branch_money_summary', { p_branch_id: props.branchId, ...range })),
      must(supabase.rpc('therapist_work_summary', { p_company_id: company.value.company_id, p_branch_id: props.branchId, ...range })),
      must(supabase.rpc('finance_report', { p_company_id: company.value.company_id, p_branch_id: props.branchId, p_group: 'DAY', ...range })),
      must(supabase.rpc('expenses_list', { p_company_id: company.value.company_id, p_branch_id: props.branchId, ...range })),
    ])
    // ค่าน้ำมันรายคนไม่อยู่ในสรุปค่าแรง: รวมจากงานที่เสร็จ (เฉพาะวันที่มีหมอวิ่ง)
    const fuel: Record<string, number> = {}
    if ((people as unknown as TherapistSummaryRow[]).some((r) => !r.employee_id)) {
      const target = branches.value.filter((b) => b.branch_id === props.branchId)
      for (const j of await fetchDoneJobs(supabase, target, range.p_from, range.p_to)) {
        if (!j.employeeId && j.fuel) fuel[j.therapist] = (fuel[j.therapist] ?? 0) + j.fuel
      }
    }
    if (s === seq) {
      const rows = (report as unknown as FinanceReport).rows
      const sum = (pick: (r: (typeof rows)[number]) => unknown) => rows.reduce((t, r) => t + n(pick(r)), 0)
      received.value = {
        cash: sum((r) => r.cash_sales), transfer: sum((r) => r.transfer_sales) + sum((r) => r.qr_sales),
        deposit: sum((r) => r.deposit_applied), refunds: sum((r) => r.refunds),
        forfeited: sum((r) => r.forfeited_deposits),
      }
      walkInFuel.value = fuel
      shopExpenses.value = (spent as unknown as ExpenseRow[])
        .filter((x) => x.status === 'RECORDED' && x.category !== 'FREELANCE_FUEL')
        .map((x) => ({ id: x.expense_id, note: x.note, amount: n(x.amount) }))
      data.value = money as unknown as MoneySummary
      staff.value = people as unknown as TherapistSummaryRow[]
      error.value = null
    }
  } catch (e) {
    if (s === seq) error.value = errorText(e, 'โหลดสรุปการเงินไม่สำเร็จ')
  } finally {
    if (s === seq) loading.value = false
  }
}
watch([() => props.branchId, chosen, () => company.value?.company_id], load, { immediate: true })
watch(() => props.tick, load) // realtime จากแดชบอร์ด (คิว/บิลเปลี่ยน)
useLiveInterval(load, 60_000)

const n = (v: unknown) => Number(v) || 0
// หมอวิ่ง (ไม่มีบัญชีพนักงาน) อยู่ในส่วนค่าใช้จ่าย
const therapists = computed(() =>
  staff.value
    .filter((r) => r.employee_id)
    .map((r) => {
      const pay = n(r.fee_estimate) + n(r.guarantee) + n(r.adjustments)
      const tips = n(r.tips)
      return {
        key: r.employee_id!, name: r.nickname, services: n(r.services), pay, tips, total: pay + tips,
        fee: n(r.fee_estimate), guarantee: n(r.guarantee), adjustments: n(r.adjustments),
      }
    })
    .filter((r) => r.services > 0 || r.total !== 0)
    .sort((a, b) => b.total - a.total || a.name.localeCompare(b.name, 'th')),
)
// หมอวิ่งได้เท่าไหร่ = ค่าแรง + ค่าน้ำมัน + ทิป
const walkIns = computed(() =>
  staff.value
    .filter((r) => !r.employee_id)
    .map((r) => {
      const fee = n(r.fee_estimate)
      const tips = n(r.tips)
      const fuel = walkInFuel.value[r.nickname] ?? 0
      return { key: `walk-${r.nickname}`, name: r.nickname, services: n(r.services), fee, fuel, tips, total: fee + fuel + tips }
    })
    .filter((r) => r.total !== 0)
    .sort((a, b) => b.total - a.total),
)
const tipsTotal = computed(() => therapists.value.reduce((sum, r) => sum + r.tips, 0))
const expenseLines = computed(() => {
  const d = data.value
  return [
    { label: 'ค่าแรงหมอวิ่ง', value: n(d?.freelance_fee) },
    { label: 'ค่าน้ำมันหมอวิ่ง', value: n(d?.freelance_fuel) },
    { label: 'รายจ่ายร้าน', value: n(d?.expenses) },
  ]
})
const expenseTotal = computed(() => expenseLines.value.reduce((sum, l) => sum + l.value, 0))
const money = (v: number) => `${v < 0 ? '−' : ''}${formatBaht(Math.abs(v))}`
const customers = computed(() => {
  const c = data.value?.customers
  // หมอที่มีบัญชีทุกคนเป็นหมอประจำ (เลิกใช้ประเภทหมอฟรีแลนซ์ใน migration 064 · รวมข้อมูลเก่าไว้ที่หมอประจำ)
  return { total: n(c?.total), regular: n(c?.REGULAR) + n(c?.FREELANCE), walkIn: n(c?.WALK_IN) }
})
// มือถือ 2×2 · จอใหญ่ 4 ช่อง
type Line = { key: string; label: string; value: string }
const tiles = computed(() => {
  const d = data.value
  if (!d) return []
  const net = n(d.net)
  const plain = 'border-border bg-muted/40'
  return [
    {
      key: 'revenue', label: 'ยอดรวมรายได้', icon: TrendingUp, value: money(n(d.revenue)), box: plain, ink: 'text-heading',
      note: `ลูกค้า ${customers.value.total} คน`,
      // เงินที่หมอได้ แยกกลุ่ม (ไม่ใช่รายได้ร้านจากหมอกลุ่มนั้น)
      lines: [
        { key: 'regular', label: 'หมอประจำ', value: money(therapists.value.reduce((sum, r) => sum + r.total, 0)) },
        { key: 'walkin', label: 'หมอวิ่ง', value: money(walkIns.value.reduce((sum, r) => sum + r.total, 0)) },
      ] as Line[],
    },
    {
      key: 'pay', label: 'ค่าแรงหมอ', icon: HandCoins, value: money(n(d.commission) + tipsTotal.value), box: plain, ink: 'text-heading',
      note: tipsTotal.value ? `รวมทิป ${formatBaht(tipsTotal.value)}` : therapists.value.length ? '' : 'ยังไม่มีค่าแรง',
      lines: therapists.value.map((r): Line => ({
        key: r.key, label: r.tips ? `${r.name} (ทิป ${formatBaht(r.tips)})` : r.name, value: money(r.total),
      })),
    },
    {
      key: 'expenses', label: 'ค่าใช้จ่าย', icon: ReceiptText, value: money(expenseTotal.value), box: plain, ink: 'text-heading',
      note: '', lines: expenseLines.value.map((l): Line => ({ key: l.label, label: l.label, value: formatBaht(l.value) })),
    },
    {
      key: 'net', label: 'ยอดเงินสุทธิ', icon: Wallet, value: money(net),
      box: net < 0 ? 'border-danger/30 bg-danger-soft/60' : 'border-success/30 bg-success-soft/60',
      ink: net < 0 ? 'text-danger-ink' : 'text-success-ink',
      note: net < 0 ? 'รายจ่ายมากกว่ารายได้' : '',
      // เงินที่รับเข้ามาวันนั้น (ก่อนหักค่าแรง/ค่าใช้จ่าย — ระบบไม่ได้เก็บว่าจ่ายออกด้วยวิธีไหนครบทุกรายการ)
      lines: [
        { key: 'cash', label: 'รับเงินสด', value: money(received.value.cash) },
        { key: 'transfer', label: 'รับเงินโอน', value: money(received.value.transfer) },
        ...(received.value.deposit ? [{ key: 'deposit', label: 'มัดจำที่หัก', value: money(received.value.deposit) }] : []),
        ...(received.value.refunds ? [{ key: 'refunds', label: 'คืนเงิน', value: money(-received.value.refunds) }] : []),
      ] as Line[],
    },
  ]
})
// รายละเอียดการคิดทั้งหมด (หน้าต่างที่เปิดเมื่อกดการ์ด)
type Row = { label: string; value: string; hint?: string }
const details = computed(() => {
  const d = data.value
  if (!d) return []
  const r = received.value
  const parts = (list: Array<[string, number]>) => list.filter(([, v]) => v !== 0).map(([k, v]) => `${k} ${money(v)}`).join(' + ')
  // ยอดรายคนรวมแล้วไม่ตรงยอดสรุป (เช่น ข้อมูลเปลี่ยนระหว่างโหลด) ให้แสดงส่วนต่าง ไม่ซ่อน
  const other = (diff: number): Row[] => (Math.abs(diff) >= 0.005 ? [{ label: 'รายการอื่น', value: money(diff) }] : [])
  const commission = n(d.commission)
  return [
    {
      title: 'ยอดรวมรายได้', total: money(n(d.revenue)),
      formula: 'เงินสด + เงินโอน + มัดจำที่หัก − คืนเงิน + มัดจำที่ริบ',
      rows: [
        { label: 'รับเงินสด', value: money(r.cash) },
        { label: 'รับเงินโอน / QR', value: money(r.transfer) },
        { label: 'มัดจำที่หัก', value: money(r.deposit) },
        { label: 'คืนเงิน', value: money(-r.refunds) },
        { label: 'มัดจำที่ริบ', value: money(r.forfeited) },
      ] as Row[],
    },
    {
      title: 'ค่ามือหมอประจำ', total: money(commission),
      formula: 'ค่ามือ + การันตี + รายการปรับ (ทิปเป็นเงินของหมอ ไม่หักจากรายได้ร้าน)',
      rows: [
        ...therapists.value.map((t): Row => ({
          label: `${t.name} · ${t.services} คิว`, value: money(t.pay),
          hint: [parts([['ค่ามือ', t.fee], ['การันตี', t.guarantee], ['ปรับ', t.adjustments]]), t.tips ? `ทิป ${money(t.tips)} (ไม่นับในยอดนี้)` : ''].filter(Boolean).join(' · '),
        })),
        ...other(commission - therapists.value.reduce((sum, t) => sum + t.pay, 0)),
      ],
    },
    {
      title: 'ค่าใช้จ่าย', total: money(expenseTotal.value),
      formula: 'ค่าแรงหมอวิ่ง + ค่าน้ำมันหมอวิ่ง + รายจ่ายร้าน',
      rows: [
        ...walkIns.value.map((w): Row => ({
          label: `หมอวิ่ง ${w.name} · ${w.services} คิว`, value: money(w.fee + w.fuel),
          hint: [parts([['ค่าแรง', w.fee], ['ค่าน้ำมัน', w.fuel]]), w.tips ? `ทิป ${money(w.tips)} (ไม่นับในยอดนี้)` : ''].filter(Boolean).join(' · '),
        })),
        ...shopExpenses.value.map((x): Row => ({ label: x.note, value: money(x.amount), hint: 'รายจ่ายร้าน' })),
        ...other(expenseTotal.value - walkIns.value.reduce((sum, w) => sum + w.fee + w.fuel, 0) - shopExpenses.value.reduce((sum, x) => sum + x.amount, 0)),
      ],
    },
    {
      title: 'ยอดเงินสุทธิ', total: money(n(d.net)),
      formula: 'รายได้ − ค่ามือหมอประจำ − ค่าใช้จ่าย',
      rows: [
        { label: 'ยอดรวมรายได้', value: money(n(d.revenue)) },
        { label: 'หัก ค่ามือหมอประจำ', value: money(-commission) },
        { label: 'หัก ค่าใช้จ่าย', value: money(-expenseTotal.value) },
      ] as Row[],
    },
  ]
})
const periodLabel = computed(() => (chosen.value ? ` ${bangkokDateLong(bangkokIso(chosen.value, '12:00'))}` : 'วันนี้'))
</script>

<template>
  <section class="rounded-xl border border-border bg-card p-4 shadow-soft sm:p-5" aria-labelledby="money-h">
    <div class="mb-4 flex flex-wrap items-center justify-between gap-3">
      <h2 id="money-h" class="m-0 text-[15px] font-semibold">สรุปการเงิน{{ periodLabel }}</h2>
      <!-- มือถือ: เต็มแถว -->
      <DayStepper v-model="day" class="w-full sm:w-72" />
    </div>

    <Alert v-if="error" variant="destructive" class="mb-4"><AlertDescription>{{ error }}</AlertDescription></Alert>

    <div v-if="!data && loading" class="grid grid-cols-2 gap-2.5 lg:grid-cols-4">
      <Skeleton v-for="i in 4" :key="i" class="h-24 rounded-lg" />
    </div>

    <ul
      v-else-if="data"
      class="m-0 grid list-none grid-cols-2 gap-2 p-0 lg:grid-cols-4"
      :class="loading ? 'opacity-60 transition-opacity' : ''"
      aria-live="polite"
    >
      <li v-for="t in tiles" :key="t.key" class="relative grid min-w-0 content-start gap-1 rounded-lg border px-2.5 py-2 transition-colors hover:border-brand-accent" :class="t.box">
        <!-- ปุ่มคลุมทั้งการ์ด กดตรงไหนก็เปิดรายละเอียด -->
        <button type="button" class="absolute inset-0 cursor-pointer rounded-lg" :aria-label="`ดูรายละเอียดการคิด ${t.label}`" @click="detailOpen = true" />
        <span class="flex items-center gap-1.5">
          <span class="grid size-5 shrink-0 place-items-center rounded-full bg-card text-brand-accent" aria-hidden="true"><component :is="t.icon" class="size-3" :stroke-width="1.6" /></span>
          <span class="min-w-0 truncate text-[13px] font-medium text-heading">{{ t.label }}</span>
        </span>
        <span class="num text-lg leading-tight font-semibold" :class="t.ink">{{ t.value }}</span>
        <span v-if="t.note" class="text-[11px] text-muted-foreground">{{ t.note }}</span>
        <dl v-if="t.lines.length" class="m-0 grid text-xs leading-5">
          <div v-for="l in t.lines" :key="l.key" class="flex justify-between gap-2">
            <dt class="min-w-0 text-muted-foreground">{{ l.label }}</dt><dd class="num m-0 shrink-0 text-foreground">{{ l.value }}</dd>
          </div>
        </dl>
      </li>
    </ul>
    <Button v-if="data" variant="outline" class="mt-3 w-full" @click="detailOpen = true">ดูรายละเอียดการคิดทั้งหมด</Button>

    <Dialog v-model:open="detailOpen">
      <DialogContent class="max-h-[90dvh] grid-rows-[auto_minmax(0,1fr)] sm:max-w-lg">
        <DialogHeader>
          <DialogTitle>รายละเอียดการคิด</DialogTitle>
          <DialogDescription>สรุปการเงิน{{ periodLabel }}</DialogDescription>
        </DialogHeader>
        <div class="-mx-6 grid content-start gap-5 overflow-y-auto px-6">
          <section v-for="g in details" :key="g.title">
            <h3 class="m-0 flex justify-between gap-3 text-[15px] font-semibold text-heading">
              <span>{{ g.title }}</span><span class="num shrink-0">{{ g.total }}</span>
            </h3>
            <p class="m-0 text-xs text-muted-foreground">{{ g.formula }}</p>
            <ul class="m-0 mt-2 list-none divide-y divide-border border-t border-border p-0 text-sm">
              <li v-for="(l, i) in g.rows" :key="i" class="flex justify-between gap-3 py-1.5">
                <span class="min-w-0 wrap-break-word">
                  {{ l.label }}
                  <span v-if="l.hint" class="block text-xs text-muted-foreground">{{ l.hint }}</span>
                </span>
                <span class="num shrink-0">{{ l.value }}</span>
              </li>
              <li v-if="!g.rows.length" class="py-1.5 text-muted-foreground">ไม่มีรายการ</li>
            </ul>
          </section>
        </div>
      </DialogContent>
    </Dialog>
  </section>
</template>
