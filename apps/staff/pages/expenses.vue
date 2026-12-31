<script setup lang="ts">
// รายจ่าย: จำนวนเงิน + หมายเหตุ + รูปหลักฐาน (บังคับ) — ไม่ผูกกับลิ้นชัก (migration 034)
// แก้: เจ้าของร้านเท่านั้น (migration 104)
// ยกเลิก: เจ้าของร้านยกเลิกได้ทันที; พนักงานส่งคำขอให้เจ้าของร้าน
// OWNER: รายจ่ายสำนักงานใหญ่, อนุมัติ/ปฏิเสธคำขอยกเลิก
import { EllipsisVertical, Fuel, Image as ImageIcon, Pencil, Plus, ReceiptText } from '@lucide/vue'
import { addDays, bangkokToday, formatBaht, type ExpenseRow } from '@ifeew/shared'



const { prompt } = useDialog()
const supabase = useSupabaseClient()
const { activeBranch, company, isOwner } = useAccess()

const scope = ref<'BRANCH' | 'HQ'>('BRANCH')
const from = ref(addDays(bangkokToday(), -6))
const to = ref(bangkokToday())
const rows = ref<ExpenseRow[]>([])
const loading = ref(false)
const saving = ref(false)
const message = ref<{ type: 'success' | 'error'; text: string } | null>(null)
const fail = (e: unknown) => (message.value = { type: 'error', text: errorText(e) })

const rangeLabel = computed(() => describeRange(from.value, to.value))
// เจ้าของร้านแยกดูได้ (พนักงานได้รับเฉพาะรายการของพนักงานจากฐานข้อมูลอยู่แล้ว — migration 106)
const who = ref<'ALL' | 'STAFF' | 'OWNER'>('ALL')
watch(scope, () => (who.value = 'ALL'))
const shown = computed(() => (who.value === 'ALL' ? rows.value : rows.value.filter((r) => !!r.by_owner === (who.value === 'OWNER'))))
const recordedCount = computed(() => shown.value.filter((r) => r.status === 'RECORDED').length)

const branchId = computed(() => (scope.value === 'HQ' ? null : activeBranch.value?.branch_id ?? null))
const total = computed(() => shown.value.filter((r) => r.status === 'RECORDED').reduce((s, r) => s + Number(r.amount), 0))

// จัดกลุ่มตามวันที่จ่าย (ล่าสุดก่อน) พร้อมยอดรวมของวัน (ไม่นับที่ยกเลิก)
const byDay = computed(() => {
  const today = bangkokToday()
  const groups = new Map<string, ExpenseRow[]>()
  for (const r of shown.value) {
    if (!groups.has(r.occurred_on)) groups.set(r.occurred_on, [])
    groups.get(r.occurred_on)!.push(r)
  }
  return [...groups.entries()]
    .sort(([a], [b]) => b.localeCompare(a))
    .map(([date, list]) => ({
      date,
      label: date === today
        ? 'วันนี้'
        : date === addDays(today, -1)
          ? 'เมื่อวาน'
          : new Date(`${date}T12:00:00+07:00`).toLocaleDateString('th-TH', { weekday: 'short', day: 'numeric', month: 'short', timeZone: 'Asia/Bangkok' }),
      rows: list,
      total: list.filter((r) => r.status === 'RECORDED').reduce((s, r) => s + Number(r.amount), 0),
    }))
})
const threshold = ref(5000)

async function load() {
  if (!company.value || (scope.value === 'BRANCH' && !activeBranch.value)) return
  loading.value = true
  try {
    rows.value = (await must(supabase.rpc('expenses_list', {
      p_company_id: company.value.company_id, p_branch_id: branchId.value, p_from: from.value, p_to: to.value,
    }))) as unknown as ExpenseRow[]
  } catch (e) {
    fail(e)
  } finally {
    loading.value = false
  }
}
watch([scope, from, to, () => activeBranch.value?.branch_id, () => company.value?.company_id], load, { immediate: true })
watch(() => company.value?.company_id, async (id) => {
  if (!id) return
  const { data } = await supabase.from('company_settings').select('large_expense_threshold').eq('company_id', id).maybeSingle()
  if (data) threshold.value = Number(data.large_expense_threshold)
}, { immediate: true })

// ---------------------------------------------------------------------------
// บันทึก / แก้รายจ่าย
// ---------------------------------------------------------------------------
const dialog = ref(false)
const form = reactive({ amount: '' as number | string, note: '', occurredOn: bangkokToday() })
const photo = ref<File | null>(null)
const photoPreview = ref<string | null>(null)
const editing = ref<ExpenseRow | null>(null) // null = บันทึกใหม่
// เจ้าของร้านบันทึกใหม่ที่สาขา: เลือกว่าเป็นของใคร (ของเจ้าของร้าน = พนักงานไม่เห็น)
const payer = ref<'STAFF' | 'OWNER'>('STAFF')
const choosePayer = computed(() => isOwner.value && !editing.value && scope.value === 'BRANCH')

function openNew() {
  openForm(null)
}

function openForm(r: ExpenseRow | null) {
  editing.value = r
  payer.value = who.value === 'OWNER' ? 'OWNER' : 'STAFF'
  Object.assign(form, r
    ? { amount: Number(r.amount), note: r.note, occurredOn: r.occurred_on }
    : { amount: '', note: '', occurredOn: bangkokToday() })
  photo.value = null
  photoPreview.value = null
  dialog.value = true
}

function onPhoto(e: Event) {
  const file = (e.target as HTMLInputElement).files?.[0] ?? null
  if (file && (file.size > 5 * 1024 * 1024 || !['image/jpeg', 'image/png', 'image/webp'].includes(file.type))) {
    message.value = { type: 'error', text: 'รองรับรูป JPG/PNG/WebP ไม่เกิน 5 MB' }
    return
  }
  photo.value = file
  photoPreview.value = file ? URL.createObjectURL(file) : null
}

async function save() {
  const target = editing.value
  if (!company.value || (!target && !photo.value) || !(Number(form.amount) > 0) || !form.note.trim()) {
    message.value = { type: 'error', text: target ? 'กรุณากรอกจำนวนเงินและหมายเหตุ' : 'กรุณากรอกจำนวนเงิน หมายเหตุ และแนบรูป' }
    return
  }
  saving.value = true
  try {
    // แก้โดยไม่เปลี่ยนรูป = ไม่ต้องอัปโหลด
    let path: string | null = null
    if (photo.value) {
      const ext = photo.value.type === 'image/png' ? 'png' : photo.value.type === 'image/webp' ? 'webp' : 'jpg'
      path = `${company.value.company_id}/${branchId.value ?? 'hq'}/${crypto.randomUUID()}.${ext}`
      const { error: upErr } = await supabase.storage.from('expense-photos').upload(path, photo.value, { contentType: photo.value.type })
      if (upErr) throw upErr
    }
    if (target) {
      await must(supabase.rpc('owner_update_expense', {
        p_expense_id: target.expense_id,
        p_amount: Number(form.amount),
        p_note: form.note.trim(),
        p_occurred_on: form.occurredOn,
        p_photo_path: path,
      }))
      dialog.value = false
      message.value = { type: 'success', text: 'แก้รายจ่ายแล้ว' }
      await load()
      return
    }
    const expense = {
      p_company_id: company.value.company_id,
      p_branch_id: branchId.value,
      p_amount: Number(form.amount),
      p_note: form.note.trim(),
      p_photo_path: path!,
      p_occurred_on: form.occurredOn,
    }
    await must(choosePayer.value && payer.value === 'STAFF'
      ? supabase.rpc('owner_record_staff_expense', { ...expense, p_branch_id: branchId.value! })
      : supabase.rpc('pos_record_expense', { ...expense, p_from_drawer: false }))
    dialog.value = false
    message.value = { type: 'success', text: Number(form.amount) > threshold.value ? 'บันทึกแล้ว (รายจ่ายสูง แจ้งเจ้าของร้าน)' : 'บันทึกรายจ่ายแล้ว' }
    await load()
  } catch (e) {
    fail(e)
  } finally {
    saving.value = false
  }
}

// รูปย่อในรายการ: เซ็น URL ทีเดียวทั้งชุด (bucket เป็น private) · ขอไม่สำเร็จ = แสดงไอคอนแทน
const thumbs = ref<Record<string, string>>({})
watch(rows, async (list) => {
  const paths = list.flatMap((r) => (r.photo_path ? [r.photo_path] : []))
  if (!paths.length) return
  const { data } = await supabase.storage.from('expense-photos').createSignedUrls(paths, 3600)
  thumbs.value = Object.fromEntries((data ?? []).flatMap((d) => (d.path && d.signedUrl ? [[d.path, d.signedUrl]] : [])))
})

// รูปเต็ม: เปิดเป็นหน้าต่างในหน้าเดิม
const viewing = ref<{ note: string; url: string | null; failed: boolean } | null>(null)
async function viewPhoto(r: ExpenseRow) {
  if (!r.photo_path) return
  const shown = { note: r.note, url: null as string | null, failed: false }
  viewing.value = shown
  const { data } = await supabase.storage.from('expense-photos').createSignedUrl(r.photo_path, 300)
  if (viewing.value?.note !== shown.note) return
  viewing.value = { note: r.note, url: data?.signedUrl ?? null, failed: !data?.signedUrl }
}

async function voidExpense(r: ExpenseRow) {
  const reason = await prompt({
    title: r.void_requested_at ? 'อนุมัติยกเลิกรายจ่าย' : 'ยกเลิกรายจ่าย',
    label: 'เหตุผล',
    defaultValue: r.void_request_reason ?? '',
    minLength: 3,
    confirmText: r.void_requested_at ? 'อนุมัติยกเลิก' : 'ยกเลิกรายจ่าย',
    cancelText: 'ปิด',
    destructive: true,
  })
  if (reason === null) return
  try {
    const res = (await must(supabase.rpc('pos_void_expense', { p_expense_id: r.expense_id, p_reason: reason.trim() }))) as string
    message.value = { type: 'success', text: res === 'REQUESTED' ? 'ส่งคำขอยกเลิกให้เจ้าของร้านแล้ว' : 'ยกเลิกรายจ่ายแล้ว' }
    await load()
  } catch (e) {
    fail(e)
  }
}

async function rejectVoid(r: ExpenseRow) {
  const note = await prompt({ title: 'ไม่อนุมัติการยกเลิก', label: 'เหตุผล (ถ้ามี)', confirmText: 'ไม่อนุมัติ' })
  if (note === null) return
  try {
    await must(supabase.rpc('pos_reject_expense_void', { p_expense_id: r.expense_id, p_note: note.trim() || null }))
    await load()
  } catch (e) {
    fail(e)
  }
}
</script>

<template>
  <div class="mx-auto max-w-4xl">
    <PageHeader title="รายจ่าย">
      <template #actions><Button @click="openNew"><Plus /> บันทึกรายจ่าย</Button></template>
    </PageHeader>

    <!-- ตัวกรอง (เจ้าของร้าน) -->
    <FilterPanel v-if="isOwner" label="ตัวกรองรายจ่าย">
      <FilterRow label="รายจ่ายของ">
        <SegmentedControl
          v-model="scope"
          :items="[{ value: 'BRANCH', label: branchLabel(activeBranch?.name) }, { value: 'HQ', label: 'สำนักงานใหญ่' }]"
          label="รายจ่ายของ"
          size="sm"
          fill
        />
      </FilterRow>
      <FilterRow v-if="scope === 'BRANCH'" label="ผู้จ่าย">
        <SegmentedControl
          v-model="who"
          :items="[{ value: 'ALL', label: 'ทั้งหมด' }, { value: 'STAFF', label: 'พนักงาน' }, { value: 'OWNER', label: 'เจ้าของร้าน' }]"
          label="ผู้จ่าย"
          size="sm"
          fill
        />
      </FilterRow>
      <FilterRow label="ช่วงวันที่">
        <DateRangeFilter v-model:from="from" v-model:to="to" />
      </FilterRow>
    </FilterPanel>

    <!-- สรุปของช่วงที่เลือก -->
    <div class="mb-3 flex items-baseline justify-between gap-3 px-1">
      <p class="m-0 min-w-0 text-[15px] text-muted-foreground">
        <span class="num">{{ recordedCount }}</span> รายการใน{{ isOwner ? rangeLabel : '7 วันล่าสุด' }}
      </p>
      <p class="m-0 shrink-0 text-[15px] text-muted-foreground">รวม <span class="num text-xl font-semibold text-heading">{{ formatBaht(total) }}</span></p>
    </div>
    <p v-if="isOwner && scope === 'BRANCH'" class="-mt-2 mb-3 px-1 text-[13px] text-muted-foreground">รายการในหน้านี้ไม่รวมค่าแรงหมอวิ่ง จึงอาจน้อยกว่า “ค่าใช้จ่าย” บนแดชบอร์ด</p>

    <MessageAlert :message="message" class="mb-4" @close="message = null" />
    <LoadingBar v-if="loading" class="mb-3" />
    <p v-if="!loading && !shown.length" class="m-0 rounded-xl border border-dashed border-input px-4 py-10 text-center text-[15px] text-muted-foreground">
      ยังไม่มีรายจ่าย — กด “บันทึกรายจ่าย” เมื่อจ่ายเงินออกจากร้าน
    </p>

    <!-- จัดตามวัน: หัววัน + ยอดรวมของวัน · แถวรายการ = ไอคอนประเภท | ชื่อ (+ผู้บันทึก/สถานะ) | ยอด | ปุ่ม -->
    <div v-if="shown.length" class="grid gap-4">
      <section v-for="d in byDay" :key="d.date" class="overflow-hidden rounded-xl border border-border bg-card" :aria-label="d.label">
        <header class="flex items-baseline justify-between gap-3 border-b border-border bg-muted/40 px-4 py-2">
          <h2 class="m-0 text-sm font-semibold text-heading">{{ d.label }}</h2>
          <span class="text-sm text-muted-foreground">รวม <span class="num font-semibold text-heading">{{ formatBaht(d.total) }}</span></span>
        </header>
        <ul class="m-0 grid list-none p-0">
          <li
            v-for="r in d.rows"
            :key="r.expense_id"
            class="grid grid-cols-[2.75rem_minmax(0,1fr)_auto_auto] items-center gap-3 border-b border-border/70 px-4 py-2.5 last:border-0"
            :class="{ 'bg-muted/40': r.status === 'VOID' }"
          >
            <button
              v-if="r.photo_path && thumbs[r.photo_path]"
              type="button"
              class="size-11 overflow-hidden rounded-lg border border-border bg-muted focus-visible:ring-3 focus-visible:ring-ring/60 focus-visible:outline-none"
              :aria-label="`ดูรูปหลักฐาน ${r.note}`"
              @click="viewPhoto(r)"
            >
              <img :src="thumbs[r.photo_path]" alt="" loading="lazy" class="size-full object-cover">
            </button>
            <span v-else class="grid size-11 place-items-center rounded-full bg-muted text-brand-accent" :title="r.category === 'FREELANCE_FUEL' ? 'ค่าน้ำมันหมอวิ่ง' : 'รายจ่ายร้าน'">
              <Fuel v-if="r.category === 'FREELANCE_FUEL'" class="size-4" /><ReceiptText v-else class="size-4" />
            </span>
            <div class="min-w-0">
              <p class="m-0 line-clamp-2 text-[15px] font-medium wrap-break-word" :class="r.status === 'VOID' ? 'text-muted-foreground line-through' : 'text-heading'">{{ r.note }}</p>
              <p class="m-0 line-clamp-2 text-[13px] text-muted-foreground">
                {{ r.recorded_by_name ?? '—' }}
                <span v-if="r.status === 'VOID'" class="text-danger-ink"> · ยกเลิกแล้ว{{ r.void_reason ? `: ${r.void_reason}` : '' }}</span>
                <span v-else-if="r.void_requested_at" class="text-pending-ink"> · รออนุมัติยกเลิก: {{ r.void_request_reason }}</span>
              </p>
            </div>
            <span class="num text-right text-[15px] font-semibold" :class="r.status === 'VOID' ? 'text-muted-foreground line-through' : 'text-heading'">{{ formatBaht(Number(r.amount)) }}</span>
            <div class="flex items-center justify-end">
              <template v-if="r.status === 'RECORDED' && isOwner && r.void_requested_at">
                <Button size="sm" variant="outline" class="text-danger-ink" @click="voidExpense(r)">อนุมัติ</Button>
                <Button size="sm" variant="ghost" @click="rejectVoid(r)">ไม่อนุมัติ</Button>
              </template>
              <DropdownMenu v-else-if="r.photo_path || (r.status === 'RECORDED' && !r.void_requested_at)">
                <DropdownMenuTrigger as-child>
                  <Button variant="ghost" size="icon-sm" aria-label="ตัวเลือกเพิ่มเติม"><EllipsisVertical /></Button>
                </DropdownMenuTrigger>
                <DropdownMenuContent align="end">
                  <DropdownMenuItem v-if="r.photo_path" @select="viewPhoto(r)"><ImageIcon /> ดูรูปหลักฐาน</DropdownMenuItem>
                  <DropdownMenuItem v-if="isOwner && r.status === 'RECORDED' && !r.void_requested_at" @select="openForm(r)">
                    <Pencil /> แก้ไขรายการนี้
                  </DropdownMenuItem>
                  <DropdownMenuItem
                    v-if="r.status === 'RECORDED' && !r.void_requested_at"
                    class="text-danger-ink focus:bg-danger-soft focus:text-danger-ink"
                    @select="voidExpense(r)"
                  >{{ isOwner ? 'ยกเลิกรายการนี้' : 'ขอยกเลิกรายการนี้' }}</DropdownMenuItem>
                </DropdownMenuContent>
              </DropdownMenu>
              <span v-else class="size-9" aria-hidden="true" />
            </div>
          </li>
        </ul>
      </section>
    </div>

    <ImageViewer
      :open="!!viewing"
      title="รูปหลักฐาน"
      :note="viewing?.note"
      :url="viewing?.url ?? null"
      :failed="viewing?.failed"
      @close="viewing = null"
    />

    <Dialog v-model:open="dialog">
      <DialogContent class="max-h-[90dvh] overflow-y-auto sm:max-w-md">
        <DialogHeader>
          <DialogTitle>{{ editing ? 'แก้รายจ่าย' : 'บันทึกรายจ่าย' }}</DialogTitle>
          <DialogDescription>{{ scope === 'HQ' ? 'สำนักงานใหญ่' : activeBranch?.name }}</DialogDescription>
        </DialogHeader>
        <form class="grid gap-4" @submit.prevent="save">
          <div v-if="choosePayer" class="grid gap-1.5">
            <SegmentedControl
              v-model="payer"
              :items="[{ value: 'STAFF', label: 'พนักงาน' }, { value: 'OWNER', label: 'เจ้าของร้าน' }]"
              label="รายจ่ายของใคร"
              fill
            />
            <p class="m-0 text-sm text-muted-foreground">{{ payer === 'OWNER' ? 'พนักงานจะไม่เห็นรายการนี้' : 'พนักงานสาขาเห็นรายการนี้' }}</p>
          </div>
          <TextField v-model="form.amount" type="number" label="จ่ายไปกี่บาท" suffix="บาท" class="num" />
          <TextareaField v-model="form.note" label="จ่ายค่าอะไร" rows="2" placeholder="เช่น ซื้อน้ำมันนวด 2 ขวด" />
          <div class="grid gap-2">
            <span class="text-sm font-medium text-heading">รูปใบเสร็จ / หลักฐาน</span>
            <p v-if="photo || editing?.photo_path" class="m-0 text-sm text-muted-foreground">เปลี่ยนรูป</p>
            <ImagePicker @change="onPhoto" />
            <img v-if="photoPreview" :src="photoPreview" alt="รูปหลักฐาน" class="max-h-48 rounded-lg border border-border object-contain">
          </div>
          <TextField v-if="isOwner" v-model="form.occurredOn" type="date" label="วันที่จ่าย" :max="bangkokToday()" />
          <Alert v-if="Number(form.amount) > threshold" variant="warning">
            <AlertDescription>เกิน {{ formatBaht(threshold) }} ถือเป็นรายจ่ายสูง ระบบจะแจ้งเจ้าของร้าน</AlertDescription>
          </Alert>
          <DialogFooter class="gap-2">
            <Button type="button" variant="outline" @click="dialog = false">ยกเลิก</Button>
            <Button type="submit" :disabled="saving">{{ saving ? 'กำลังบันทึก…' : 'บันทึก' }}</Button>
          </DialogFooter>
        </form>
      </DialogContent>
    </Dialog>
  </div>
</template>
