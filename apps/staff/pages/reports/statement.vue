<script setup lang="ts">
// OWNER: Statement ของร้าน (รายการเงินเข้า/ออกเรียงตามเวลา + ยอดสะสม) — RPC shop_statement (migration 080)
//   จอ: รายการแบบ list จัดกลุ่มตามวัน (อ่านง่ายบนมือถือ)
//   PDF: ปุ่มดาวน์โหลด → หน้าต่างพิมพ์ของเบราว์เซอร์ → "บันทึกเป็น PDF" · เอกสารพิมพ์เป็นตารางแบบ statement ธนาคาร (A4)
import { ArrowLeftRight, ArrowUpRight, Banknote, FileDown, QrCode, Wallet } from '@lucide/vue'
import { bangkokToday } from '@ifeew/shared'

definePageMeta({ ownerOnly: true })

interface StatementRow { date: string; time: string | null; branch: string | null; branch_code: string | null; title: string; detail: string | null; method: string | null; tip?: string | null; in: number; out: number; slips?: Slip[] }
interface Slip { kind: 'payment' | 'deposit' | 'expense'; path: string }
interface Statement {
  company: { name: string; legal_name: string | null; tax_id: string | null } | null
  branch: { name: string; code: string; address: string | null; phone: string | null } | null
  from: string
  to: string
  generated_at: string
  rows: StatementRow[]
}

const supabase = useSupabaseClient()
const { company, branches } = useAccess()

const today = bangkokToday()
const branchId = ref<string | null>(null)
const from = ref(`${today.slice(0, 7)}-01`)
const to = ref(today)
const data = ref<Statement | null>(null)
const loading = ref(false)
const error = ref<string | null>(null)

const branchItems = computed(() => [{ value: null, title: 'ทุกสาขา' }, ...branches.value.map((b) => ({ value: b.branch_id, title: b.name }))])

async function load() {
  if (!company.value) return
  loading.value = true
  try {
    data.value = (await must(supabase.rpc('shop_statement', {
      p_company_id: company.value.company_id, p_branch_id: branchId.value, p_from: from.value, p_to: to.value,
    }))) as unknown as Statement
    error.value = null
  } catch (e) {
    error.value = errorText(e, 'โหลด statement ไม่สำเร็จ')
  } finally {
    loading.value = false
  }
}
watch([branchId, from, to, () => company.value?.company_id], load, { immediate: true })

// ยอดสะสม (เริ่ม 0 ต้นงวด)
const rows = computed(() => {
  let bal = 0
  return (data.value?.rows ?? []).map((r) => {
    bal += Number(r.in) - Number(r.out)
    return { ...r, in: Number(r.in), out: Number(r.out), balance: bal }
  })
})
const sumIn = computed(() => rows.value.reduce((s, r) => s + r.in, 0))
const sumOut = computed(() => rows.value.reduce((s, r) => s + r.out, 0))
const countIn = computed(() => rows.value.filter((r) => r.in > 0).length)
const countOut = computed(() => rows.value.filter((r) => r.out > 0).length)
const net = computed(() => sumIn.value - sumOut.value)
const allBranches = computed(() => !data.value?.branch)
// PDF: แสดงวันที่เฉพาะแถวแรกของแต่ละวัน
const docRows = computed(() => rows.value.map((r, i) => ({ ...r, firstOfDay: i === 0 || rows.value[i - 1]!.date !== r.date })))

// จอ: จัดกลุ่มตามวัน (ใหม่สุดก่อน)
const days = computed(() => {
  const m = new Map<string, typeof rows.value>()
  for (const r of rows.value) m.set(r.date, [...(m.get(r.date) ?? []), r])
  return [...m.entries()].reverse().map(([date, list]) => ({
    date, list: [...list].reverse(), closing: list[list.length - 1]!.balance,
    in: list.reduce((s, r) => s + r.in, 0), out: list.reduce((s, r) => s + r.out, 0),
  }))
})

// "ค่าบริการ · หมอ รดา" → ชื่อรายการ + ชื่อหมอ (แยกบรรทัดให้ชื่อยาวไม่บีบตัวเลข)
function splitTitle(title: string) {
  const i = title.lastIndexOf(' · หมอ ')
  return i < 0 ? { main: title, who: null as string | null } : { main: title.slice(0, i), who: title.slice(i + 7) }
}
// ไอคอนหน้ารายการ: เงินเข้า = วิธีที่รับ · เงินออก = ลูกศรออก (ชื่อวิธีจ่ายมีเป็นข้อความในบรรทัดรอง)
function mark(r: { in: number; method: string | null }) {
  if (!r.in) return { icon: ArrowUpRight, cls: 'bg-danger-soft text-danger-ink' }
  if (r.method === 'เงินสด') return { icon: Banknote, cls: 'bg-success-soft text-success-ink' }
  const icon = r.method === 'โอน' ? ArrowLeftRight : r.method === 'QR' ? QrCode : Wallet
  return { icon, cls: 'bg-secondary text-secondary-foreground' }
}
// กดรายการ = ดูรายละเอียดเต็ม (ชื่อยาว ทิป และยอดของรายการนั้น)
const picked = ref<(typeof rows.value)[number] | null>(null)
const pickedNote = computed(() => {
  const r = picked.value
  return r ? [longDate(r.date), r.time ? `${r.time} น.` : null, r.branch ?? 'ส่วนกลาง'].filter(Boolean).join(' · ') : ''
})
const viewing = ref<string | null>(null) // รูปที่เปิดดูเต็ม
watch(picked, () => (viewing.value = null))
// รูปสลิป/หลักฐานของรายการที่เปิดอยู่ (ลิงก์ชั่วคราว โหลดเมื่อกดดูเท่านั้น)
const { call } = useEdgeFunction()
const slipImages = ref<Array<{ url: string | null }>>([])
const slipsLoading = ref(false)
async function slipUrl({ kind, path }: Slip) {
  if (kind === 'payment') return (await call<{ url: string }>('payment-slip-url', { slip_path: path })).url
  const bucket = kind === 'deposit' ? 'booking-slips' : 'expense-photos'
  const { data, error } = await supabase.storage.from(bucket).createSignedUrl(path, 600)
  if (error) throw error
  return data.signedUrl
}
watch(picked, async (r) => {
  slipImages.value = []
  slipsLoading.value = !!r?.slips?.length
  if (!r?.slips?.length) return
  const images = await Promise.all(r.slips.map(async (x) => ({ url: await slipUrl(x).catch(() => null) })))
  if (picked.value !== r) return // กดรายการอื่นไปแล้ว
  slipImages.value = images
  slipsLoading.value = false
})
// โอน/QR แต่ไม่มีรูป (เช่น ยืนยันเอง) — บอกให้รู้ว่าไม่มี ไม่ใช่โหลดไม่ขึ้น
const missingSlip = computed(() => picked.value?.slips?.length === 0 && /โอน|QR/.test(picked.value.method ?? ''))
const money = (n: number) => n.toLocaleString('th-TH', { minimumFractionDigits: 2, maximumFractionDigits: 2 })
const signed = (n: number) => (n < 0 ? `-${money(-n)}` : money(n))
const shortDate = (d: string) => new Date(`${d}T12:00:00+07:00`).toLocaleDateString('th-TH', { day: '2-digit', month: '2-digit', year: '2-digit', timeZone: 'Asia/Bangkok' })
const dayName = (d: string) => new Date(`${d}T12:00:00+07:00`).toLocaleDateString('th-TH', { weekday: 'long', day: 'numeric', month: 'short', timeZone: 'Asia/Bangkok' })
const longDate = (d: string) => new Date(`${d}T12:00:00+07:00`).toLocaleDateString('th-TH', { weekday: 'short', day: 'numeric', month: 'short', year: 'numeric', timeZone: 'Asia/Bangkok' })
const printedAt = computed(() => data.value
  ? new Date(data.value.generated_at).toLocaleString('th-TH', { day: '2-digit', month: '2-digit', year: '2-digit', hour: '2-digit', minute: '2-digit', timeZone: 'Asia/Bangkok' })
  : '')

function downloadPdf() {
  if (!data.value) return
  const prev = document.title
  // ชื่อไฟล์ที่เบราว์เซอร์เสนอตอน "บันทึกเป็น PDF"
  document.title = `statement_${data.value.branch?.code ?? 'ALL'}_${from.value}_${to.value}`
  const restore = () => {
    document.title = prev
    window.removeEventListener('afterprint', restore)
  }
  window.addEventListener('afterprint', restore)
  window.print()
}
</script>

<template>
  <div>
    <div class="mx-auto max-w-4xl print:hidden">
      <PageHeader title="Statement ร้าน">
        <template #actions>
          <Button :disabled="!data || loading" @click="downloadPdf"><FileDown /> ดาวน์โหลด PDF</Button>
        </template>
      </PageHeader>

      <FilterPanel label="ตัวกรอง statement">
        <FilterRow label="สาขา">
          <SelectField v-model="branchId" :items="branchItems" aria-label="สาขา" class="w-full sm:w-64" />
        </FilterRow>
        <FilterRow label="ช่วงวันที่">
          <DateRangeFilter v-model:from="from" v-model:to="to" :presets="['month', 'last-month', 'year']" :max="today" />
        </FilterRow>
      </FilterPanel>

      <Alert v-if="error" variant="destructive" class="mb-4"><AlertDescription>{{ error }}</AlertDescription></Alert>
      <LoadingBar v-if="loading" class="mb-3" />

      <template v-if="data">
        <!-- สรุปช่วง: ยอดสุทธิเป็นตัวหลัก เงินเข้า/ออกอยู่ใต้ในกรอบเดียวกัน -->
        <section class="mb-5 overflow-hidden rounded-2xl border border-border bg-card" aria-label="สรุปช่วง">
          <div class="grid justify-items-center gap-0.5 bg-primary px-4 py-4 text-primary-foreground">
            <span class="text-[13px] opacity-90">คงเหลือสุทธิ</span>
            <span class="num text-3xl leading-tight font-semibold">{{ signed(net) }}</span>
          </div>
          <dl class="m-0 grid grid-cols-2 divide-x divide-border text-center">
            <div class="grid gap-0.5 px-3 py-2">
              <dt class="text-xs text-muted-foreground">เงินเข้า {{ countIn }} รายการ</dt>
              <dd class="num m-0 text-base font-semibold text-success-ink">+{{ money(sumIn) }}</dd>
            </div>
            <div class="grid gap-0.5 px-3 py-2">
              <dt class="text-xs text-muted-foreground">เงินออก {{ countOut }} รายการ</dt>
              <dd class="num m-0 text-base font-semibold text-danger-ink">−{{ money(sumOut) }}</dd>
            </div>
          </dl>
        </section>

        <p v-if="!rows.length" class="m-0 rounded-2xl border border-border bg-card px-4 py-10 text-center text-sm text-muted-foreground">ไม่มีรายการในช่วงนี้</p>

        <!-- รายการตามวัน: หัววันอยู่นอกกรอบ ยอดสิ้นวันชิดขวา -->
        <section v-for="g in days" :key="g.date" class="mb-4" :aria-label="longDate(g.date)">
          <header class="flex items-end justify-between gap-3 px-1 pb-1.5">
            <div class="min-w-0">
              <h2 class="m-0 text-[15px] font-semibold text-heading">{{ dayName(g.date) }}</h2>
              <p class="num m-0 flex flex-wrap gap-x-2 text-xs">
                <span v-if="g.in" class="text-success-ink">+{{ money(g.in) }}</span>
                <span v-if="g.out" class="text-danger-ink">−{{ money(g.out) }}</span>
              </p>
            </div>
            <p class="m-0 grid shrink-0 justify-items-end text-xs text-muted-foreground">
              ยอดสิ้นวัน
              <span class="num text-[15px] font-semibold text-heading">{{ signed(g.closing) }}</span>
            </p>
          </header>
          <ul class="m-0 grid list-none divide-y divide-border overflow-hidden rounded-2xl border border-border bg-card p-0">
            <li v-for="(r, i) in g.list" :key="i">
              <button
                type="button"
                class="grid w-full cursor-pointer grid-cols-[2rem_minmax(0,1fr)_auto] items-start gap-x-2.5 px-3 py-2 text-left hover:bg-muted/60 focus-visible:ring-3 focus-visible:ring-ring/50 focus-visible:outline-none focus-visible:ring-inset sm:grid-cols-[2rem_minmax(0,1fr)_auto_7rem]"
                @click="picked = r"
              >
              <span class="mt-0.5 grid size-8 place-items-center rounded-full" :class="mark(r).cls" aria-hidden="true">
                <component :is="mark(r).icon" class="size-4" />
              </span>
              <div class="min-w-0">
                <p class="m-0 text-sm leading-snug font-medium text-heading">{{ splitTitle(r.title).main }}</p>
                <p class="m-0 mt-0.5 flex flex-wrap gap-x-1.5 text-xs text-muted-foreground">
                  <span class="num">{{ r.time }}</span>
                  <span v-if="splitTitle(r.title).who">· หมอ {{ splitTitle(r.title).who }}</span>
                  <span v-if="r.method">· {{ r.method }}</span>
                  <span v-if="allBranches && branches.length > 1 && r.branch">· {{ r.branch }}</span>
                  <span v-if="r.detail">· {{ r.detail }}</span>
                </p>
                <p v-if="r.tip" class="m-0 mt-1 w-fit rounded-md bg-success-soft px-1.5 py-0.5 text-xs font-medium text-success-ink">ทิป {{ r.tip }}</p>
              </div>
              <div class="num grid content-start justify-items-end text-right">
                <span v-if="r.in" class="text-[15px] leading-snug font-semibold text-success-ink">+{{ money(r.in) }}</span>
                <span v-if="r.out && !r.in" class="text-[15px] leading-snug font-semibold text-danger-ink">−{{ money(r.out) }}</span>
                <span v-else-if="r.out" class="text-xs text-muted-foreground">ค่าแรง −{{ money(r.out) }}</span>
              </div>
              <span class="num hidden text-right text-xs leading-5 text-muted-foreground sm:block">{{ signed(r.balance) }}</span>
              </button>
            </li>
          </ul>
        </section>

        <p class="m-0 mt-2 text-sm text-muted-foreground">
          เงินเข้า = ค่าบริการที่ชำระแล้วและมัดจำที่ริบ · เงินออก = ค่าแรงหมอ การันตี/รายการปรับ รายจ่าย และคืนเงินลูกค้า · ไม่รวมทิป · ยอดคงเหลือเริ่มนับ 0 ที่วันแรกของช่วง
        </p>
      </template>
    </div>

    <!-- รายละเอียดรายการที่กด: ยอดเงินเป็นตัวหลัก → ส่วนแบ่ง → สลิป -->
    <Dialog :open="!!picked" @update:open="(v) => !v && (picked = null)">
      <DialogContent v-if="picked" class="max-h-[90dvh] gap-3 overflow-y-auto p-4 sm:max-w-md">
        <DialogHeader class="gap-0.5 pr-8 text-left">
          <DialogTitle class="leading-snug">{{ splitTitle(picked.title).main }}</DialogTitle>
          <DialogDescription>{{ pickedNote }}</DialogDescription>
        </DialogHeader>

        <div class="grid justify-items-center gap-1 rounded-xl px-4 py-3" :class="picked.in ? 'bg-success-soft text-success-ink' : 'bg-danger-soft text-danger-ink'">
          <span class="flex items-center gap-1.5 text-[13px] font-medium">
            <component :is="mark(picked).icon" class="size-4" aria-hidden="true" />
            {{ picked.in ? 'เงินเข้า' : 'เงินออก' }}<template v-if="picked.method"> · {{ picked.method }}</template>
          </span>
          <span class="num text-3xl leading-tight font-semibold">{{ picked.in ? `+${money(picked.in)}` : `−${money(picked.out)}` }}</span>
        </div>

        <dl class="num m-0 divide-y divide-border rounded-xl border border-border px-3.5 text-sm">
          <div v-if="splitTitle(picked.title).who" class="flex justify-between gap-4 py-2">
            <dt class="shrink-0 text-muted-foreground">หมอ</dt><dd class="m-0 min-w-0 text-right break-words text-heading">{{ splitTitle(picked.title).who }}</dd>
          </div>
          <div v-if="picked.in && picked.out" class="flex justify-between gap-4 py-2">
            <dt class="shrink-0 text-muted-foreground">ค่าแรงหมอ</dt><dd class="m-0 min-w-0 text-right break-words text-danger-ink">−{{ money(picked.out) }}</dd>
          </div>
          <div v-if="picked.in && picked.out" class="flex justify-between gap-4 py-2">
            <dt class="shrink-0 text-muted-foreground">ร้านได้</dt><dd class="m-0 min-w-0 text-right break-words font-semibold text-heading">{{ signed(picked.in - picked.out) }}</dd>
          </div>
          <div v-if="picked.tip" class="flex justify-between gap-4 py-2">
            <dt class="shrink-0 text-muted-foreground">ทิป (ไม่นับในยอด)</dt><dd class="m-0 min-w-0 text-right break-words text-heading">{{ picked.tip }}</dd>
          </div>
          <div v-if="picked.detail" class="flex justify-between gap-4 py-2">
            <dt class="shrink-0 text-muted-foreground">รายละเอียด</dt><dd class="m-0 min-w-0 text-right break-words text-heading">{{ picked.detail }}</dd>
          </div>
          <div class="flex justify-between gap-4 py-2">
            <dt class="shrink-0 text-muted-foreground">คงเหลือหลังรายการ</dt><dd class="m-0 min-w-0 text-right break-words text-heading">{{ signed(picked.balance) }}</dd>
          </div>
        </dl>

        <p v-if="slipsLoading" class="m-0 text-sm text-muted-foreground">กำลังโหลดรูปสลิป…</p>
        <p v-else-if="missingSlip" class="m-0 text-sm text-muted-foreground">รายการนี้ไม่มีรูปสลิป</p>
        <div v-if="slipImages.length" class="grid gap-2">
          <p class="m-0 flex items-baseline justify-between gap-2 text-sm font-medium text-heading">
            {{ picked.slips?.[0]?.kind === 'payment' ? 'สลิปของบิลนี้' : 'รูปสลิป / หลักฐาน' }}
            <span class="text-xs font-normal text-muted-foreground">แตะรูปเพื่อขยาย</span>
          </p>
          <template v-for="(img, n) in slipImages" :key="n">
            <button
              v-if="img.url"
              type="button"
              class="cursor-zoom-in overflow-hidden rounded-xl border border-border bg-muted p-0 focus-visible:ring-3 focus-visible:ring-ring/50 focus-visible:outline-none"
              aria-label="เปิดรูปเต็ม"
              @click="viewing = img.url"
            >
              <img :src="img.url" alt="สลิปโอนเงิน" class="mx-auto block h-[28dvh] min-h-44 w-full object-contain">
            </button>
            <p v-else class="m-0 text-sm text-danger-ink">โหลดรูปไม่สำเร็จ ลองปิดแล้วเปิดใหม่</p>
          </template>
        </div>
      </DialogContent>
    </Dialog>
    <ImageViewer v-if="viewing" open title="สลิป" :note="pickedNote" :url="viewing" @close="viewing = null" />

    <!-- เอกสารสำหรับพิมพ์ / PDF (แสดงเฉพาะตอนพิมพ์) · สีกำหนดตายตัว ไม่ขึ้นกับธีมมืด/สว่างของเครื่อง -->
    <Teleport to="body">
      <article v-if="data" id="statement-doc" class="sd">
        <header class="sd-head">
          <div class="sd-brand">
            <BrandMark class="sd-mark" />
            <div>
              <p class="sd-company">{{ data.company?.name }}</p>
              <p v-if="data.company?.legal_name && data.company.legal_name !== data.company.name" class="sd-sub">{{ data.company.legal_name }}</p>
              <p v-if="data.company?.tax_id" class="sd-sub">เลขประจำตัวผู้เสียภาษี <span class="sd-num">{{ data.company.tax_id }}</span></p>
            </div>
          </div>
          <div class="sd-title">
            <p class="sd-eyebrow">SHOP STATEMENT</p>
            <p class="sd-h1">รายการเดินบัญชีร้าน</p>
          </div>
        </header>

        <section class="sd-info">
          <dl class="sd-meta">
            <dt>สาขา</dt><dd>{{ data.branch ? data.branch.name : 'ทุกสาขา' }}</dd>
            <template v-if="data.branch?.address"><dt>ที่อยู่</dt><dd>{{ data.branch.address }}</dd></template>
            <template v-if="data.branch?.phone"><dt>โทร</dt><dd class="sd-num">{{ data.branch.phone }}</dd></template>
            <dt>ช่วงวันที่</dt><dd class="sd-num">{{ shortDate(data.from) }} – {{ shortDate(data.to) }}</dd>
            <dt>ออกเอกสาร</dt><dd class="sd-num">{{ printedAt }} น.</dd>
          </dl>
          <div class="sd-sum">
            <div class="sd-sum-row"><span>เงินเข้า <small>{{ countIn }} รายการ</small></span><span class="sd-num sd-in">{{ money(sumIn) }}</span></div>
            <div class="sd-sum-row"><span>เงินออก <small>{{ countOut }} รายการ</small></span><span class="sd-num sd-out">{{ money(sumOut) }}</span></div>
            <div class="sd-sum-net"><span>คงเหลือสุทธิ</span><span class="sd-num">{{ signed(net) }} <small>บาท</small></span></div>
          </div>
        </section>

        <table class="sd-table">
          <colgroup>
            <col class="sd-c-date"><col><col class="sd-c-amt"><col class="sd-c-amt"><col class="sd-c-amt"><col v-if="allBranches" class="sd-c-br">
          </colgroup>
          <thead>
            <tr>
              <th>วันที่</th>
              <th>รายการ</th>
              <th class="r">เงินออก</th>
              <th class="r">เงินเข้า</th>
              <th class="r">ยอดคงเหลือ</th>
              <th v-if="allBranches" class="c">สาขา</th>
            </tr>
          </thead>
          <tbody>
            <tr v-if="!rows.length"><td :colspan="allBranches ? 6 : 5" class="sd-empty">ไม่มีรายการในช่วงนี้</td></tr>
            <tr v-for="(r, i) in docRows" :key="i" :class="{ 'sd-newday': r.firstOfDay && i > 0 }">
              <td class="sd-num">
                <span v-if="r.firstOfDay" class="sd-date">{{ shortDate(r.date) }}</span>
                <span class="sd-time">{{ r.time ?? '' }}</span>
              </td>
              <td>
                {{ r.title }}
                <span v-if="r.method" class="sd-detail">จ่ายด้วย: {{ r.method }}</span>
                <span v-if="r.detail" class="sd-detail">{{ r.detail }}</span>
                <span v-if="r.tip" class="sd-detail">ทิป (ไม่นับในยอด): {{ r.tip }}</span>
              </td>
              <td class="r sd-num sd-out">{{ r.out ? money(r.out) : '' }}</td>
              <td class="r sd-num sd-in">{{ r.in ? money(r.in) : '' }}</td>
              <td class="r sd-num sd-bal" :class="{ 'sd-neg': r.balance < 0 }">{{ signed(r.balance) }}</td>
              <td v-if="allBranches" class="c sd-br">{{ r.branch ? (provinceAbbr(r.branch) ?? r.branch_code) : 'HQ' }}</td>
            </tr>
          </tbody>
          <tfoot v-if="rows.length">
            <tr>
              <td colspan="2">รวม {{ rows.length }} รายการ</td>
              <td class="r sd-num sd-out">{{ money(sumOut) }}</td>
              <td class="r sd-num sd-in">{{ money(sumIn) }}</td>
              <td class="r sd-num sd-bal" :class="{ 'sd-neg': net < 0 }">{{ signed(net) }}</td>
              <td v-if="allBranches" />
            </tr>
          </tfoot>
        </table>

        <footer class="sd-foot">
          <p>เงินเข้า = ค่าบริการที่ชำระแล้วและมัดจำที่ริบ · เงินออก = ค่าแรงหมอ การันตี/รายการปรับ รายจ่าย และคืนเงินลูกค้า · ไม่รวมทิป</p>
          <p>ยอดคงเหลือเริ่มนับ 0 ณ วันแรกของช่วง · เอกสารนี้ออกจากระบบโดยอัตโนมัติ ไม่ใช่ใบเสร็จรับเงิน</p>
        </footer>
      </article>
    </Teleport>
  </div>
</template>

<style>
#statement-doc { display: none; }
@media print {
  @page {
    size: A4;
    margin: 12mm 11mm 14mm;
    @bottom-right { content: "หน้า " counter(page) " / " counter(pages); font-size: 8pt; color: #8a7b6d; font-family: sans-serif; }
  }
  html, body { background: #fff !important; }
  /* เอกสารถูก teleport ไปใต้ body → ซ่อนแอปทั้งหมด เหลือแต่เอกสาร */
  body > *:not(#statement-doc) { display: none !important; }
  #statement-doc { display: block; }
}

.sd {
  --ink: #2f261f; --heading: #514337; --muted: #8a7b6d; --line: #e6dbcf; --tint: #f6efe7;
  --teak: #93704f; --in: #3f6b4e; --out: #9e5149;
  color: var(--ink); font-size: 9.5pt; line-height: 1.45;
  -webkit-print-color-adjust: exact; print-color-adjust: exact;
}
.sd p { margin: 0; }
.sd-num { font-variant-numeric: tabular-nums; }

.sd-head {
  display: flex; align-items: flex-end; justify-content: space-between; gap: 24px;
  padding-bottom: 14px; border-bottom: 2.5pt solid var(--teak);
}
.sd-brand { display: flex; align-items: center; gap: 12px; }
.sd-mark { width: 40px; height: 58px; object-fit: contain; }
.sd-company { font-size: 16pt; font-weight: 700; color: var(--heading); line-height: 1.2; }
.sd-sub { font-size: 8.5pt; color: var(--muted); }
.sd-title { text-align: right; }
.sd-eyebrow { font-size: 7.5pt; font-weight: 600; letter-spacing: .18em; color: var(--teak); }
.sd-h1 { font-size: 15pt; font-weight: 700; color: var(--heading); line-height: 1.25; }

.sd-info { display: grid; grid-template-columns: 1fr 230px; gap: 20px; padding: 16px 0 18px; }
.sd-meta { display: grid; grid-template-columns: auto 1fr; gap: 4px 16px; margin: 0; align-content: start; }
.sd-meta dt { color: var(--muted); }
.sd-meta dd { margin: 0; color: var(--ink); }
.sd-sum { background: var(--tint); border-radius: 10px; padding: 10px 14px; display: grid; gap: 4px; break-inside: avoid; }
.sd-sum-row { display: flex; justify-content: space-between; gap: 12px; }
.sd-sum-row small { color: var(--muted); font-size: 8pt; margin-left: 4px; }
.sd-sum-net {
  display: flex; justify-content: space-between; align-items: baseline; gap: 12px;
  margin-top: 4px; padding-top: 6px; border-top: 1px solid var(--line);
  font-weight: 700; color: var(--heading);
}
.sd-sum-net .sd-num { font-size: 13pt; }
.sd-sum-net small { font-size: 8pt; font-weight: 400; color: var(--muted); }
.sd-in { color: var(--in); }
.sd-out { color: var(--out); }

.sd-table { width: 100%; border-collapse: collapse; table-layout: fixed; }
.sd-c-date { width: 76px; }
.sd-c-amt { width: 84px; }
.sd-c-br { width: 66px; }
.sd-table thead { display: table-header-group; }
.sd-table tfoot { display: table-row-group; }
.sd-table th { white-space: nowrap;
  background: var(--tint); color: var(--heading); font-weight: 600; font-size: 8.5pt;
  text-align: left; padding: 7px 8px; border-bottom: 1px solid var(--line);
}
.sd-table td { padding: 6px 8px; vertical-align: top; border-bottom: 1px solid #f0e8de; overflow-wrap: anywhere; }
.sd-table tbody tr { break-inside: avoid; }
.sd-table tr.sd-newday td { border-top: 1px solid var(--line); }
.sd-table .r { text-align: right; }
.sd-table .c { text-align: center; }
.sd-date { display: block; white-space: nowrap; font-weight: 600; color: var(--heading); }
.sd-time { display: block; font-size: 8pt; color: var(--muted); }
.sd-detail { display: block; font-size: 8pt; color: var(--muted); }
.sd-bal { font-weight: 600; color: var(--heading); }
.sd-neg { color: var(--out); }
.sd-br { white-space: nowrap; }
.sd-empty { text-align: center; color: var(--muted); padding: 24px 8px !important; }
.sd-table tfoot td {
  border-top: 1.5pt solid var(--heading); border-bottom: none; padding-top: 8px;
  font-weight: 700; color: var(--heading);
}

.sd-foot { margin-top: 18px; padding-top: 10px; border-top: 1px solid var(--line); font-size: 7.5pt; color: var(--muted); display: grid; gap: 2px; }
</style>
