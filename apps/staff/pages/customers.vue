<script setup lang="ts">
// รายการ (OWNER): งานนวดที่ทำเสร็จของสาขา แยกตามวัน — วันไหนมีอะไรบ้าง ใครทำ จ่ายแบบไหน
import { ChevronRight, Pencil } from '@lucide/vue'
import { addDays, bangkokTime, bangkokToday, formatBaht, formatQueueNumber } from '@ifeew/shared'

definePageMeta({ ownerOnly: true })

const NuxtLink = resolveComponent('NuxtLink')
const supabase = useSupabaseClient()
const { activeBranch } = useAccess()

// ดูหลายวัน (ช่วง) หรือทีละวัน ‹ วันที่ ›
const view = ref<'range' | 'day'>('day')
const day = ref(bangkokToday())
const rangeFrom = ref(addDays(bangkokToday(), -6))
const rangeTo = ref(bangkokToday())
const from = computed(() => (view.value === 'day' ? day.value : rangeFrom.value))
const to = computed(() => (view.value === 'day' ? day.value : rangeTo.value))
const jobs = ref<DoneJob[] | null>(null)
const error = ref<string | null>(null)

// กันผลของช่วงก่อนหน้ามาทับ เมื่อเปลี่ยนช่วงเร็ว ๆ
let seq = 0
async function load(quiet = false) {
  const branch = activeBranch.value
  const s = ++seq
  if (!quiet) jobs.value = null
  error.value = null
  if (!branch) return
  try {
    const data = await fetchDoneJobs(supabase, [branch], from.value, to.value)
    if (s === seq) jobs.value = data
  } catch (e) {
    if (s === seq) error.value = errorText(e, 'โหลดรายการไม่สำเร็จ')
  }
}
watch([from, to, () => activeBranch.value?.branch_id], () => load(), { immediate: true })

// แก้หมอ / บริการ / วิธีรับเงิน ด้วยหน้าต่างเดียวกับหน้าคิว (กติกาบังคับที่ฐานข้อมูล)
const editTarget = ref<{ id: string; title: string } | null>(null)
const openEdit = (j: DoneJob) => (editTarget.value = { id: j.queueId, title: `คิว ${formatQueueNumber(j.queue)}` })

const sum = (list: DoneJob[]) => list.reduce((s, j) => s + j.price, 0)

function dayLabel(date: string) {
  const today = bangkokToday()
  if (date === today) return 'วันนี้'
  if (date === addDays(today, -1)) return 'เมื่อวาน'
  return new Date(`${date}T12:00:00+07:00`).toLocaleDateString('th-TH', { weekday: 'short', day: 'numeric', month: 'short', timeZone: 'Asia/Bangkok' })
}
// วันล่าสุดก่อน · ในวันเรียงงานที่เสร็จล่าสุดก่อน (เรียงมาจาก fetchDoneJobs แล้ว)
const days = computed(() => {
  const groups = new Map<string, DoneJob[]>()
  for (const j of jobs.value ?? []) {
    if (!groups.has(j.date)) groups.set(j.date, [])
    groups.get(j.date)!.push(j)
  }
  return [...groups.entries()]
    .sort(([a], [b]) => b.localeCompare(a))
    .map(([date, list]) => ({ date, label: dayLabel(date), list, total: sum(list) }))
})
</script>

<template>
  <div class="mx-auto max-w-4xl">
    <PageHeader title="รายการ" />

    <!-- ตัวกรองแบบกะทัดรัด: ไม่มีกรอบ/หัวข้อ เพราะปุ่มและช่องวันที่บอกตัวเองอยู่แล้ว -->
    <section class="mb-3 grid gap-2" aria-label="ตัวกรองรายการ">
      <SegmentedControl v-model="view" :items="[{ value: 'day', label: 'วันเดียว' }, { value: 'range', label: 'หลายวัน' }]" label="ดูเป็น" size="sm" fill />
      <DayStepper v-if="view === 'day'" v-model="day" class="w-full sm:w-72" />
      <DateRangeFilter v-else v-model:from="rangeFrom" v-model:to="rangeTo" />
    </section>

    <Alert v-if="error" variant="destructive" class="mb-4"><AlertDescription>{{ error }}</AlertDescription></Alert>
    <LoadingBar v-else-if="!jobs" />
    <template v-else>
      <div class="mb-3 flex items-baseline justify-between gap-3 px-1">
        <p class="m-0 text-[15px] text-muted-foreground"><span class="num">{{ jobs.length }}</span> รายการ</p>
        <p class="m-0 text-[15px] text-muted-foreground">รวม <span class="num text-xl font-semibold text-heading">{{ formatBaht(sum(jobs)) }}</span></p>
      </div>

      <p v-if="!jobs.length" class="m-0 rounded-xl border border-dashed border-input px-4 py-10 text-center text-[15px] text-muted-foreground">
        {{ view === 'day' ? 'ไม่มีรายการในวันนี้' : 'ไม่มีรายการในช่วงนี้' }}
      </p>

      <div v-else class="grid gap-4">
        <section v-for="d in days" :key="d.date" class="overflow-hidden rounded-xl border border-border bg-card" :aria-label="d.label">
          <header class="flex items-baseline justify-between gap-3 border-b border-border bg-muted/40 px-4 py-2">
            <h2 class="m-0 text-sm font-semibold text-heading">{{ d.label }} <span class="num font-normal text-muted-foreground">{{ d.list.length }} รายการ</span></h2>
            <span class="text-sm text-muted-foreground">รวม <span class="num font-semibold text-heading">{{ formatBaht(d.total) }}</span></span>
          </header>
          <ul class="m-0 grid list-none divide-y divide-border/70 p-0">
            <li v-for="j in d.list" :key="j.id" class="flex items-center">
              <!-- มีบิลจ่ายแล้วจึงกดดูบิลได้ (หน้าชำระเงินจะออกบิลใหม่ให้ถ้ายังไม่มี) -->
              <component
                :is="j.method ? NuxtLink : 'div'"
                :to="j.method ? `/checkout/${j.orderId}` : undefined"
                class="grid min-w-0 flex-1 grid-cols-[2.5rem_minmax(0,1fr)_auto_1rem] items-center gap-2 py-2.5 pr-1 pl-3 text-inherit no-underline"
                :class="j.method && 'hover:bg-muted focus-visible:ring-3 focus-visible:ring-ring/50 focus-visible:outline-none focus-visible:ring-inset'"
              >
                <span class="num text-lg leading-none font-semibold text-heading">{{ formatQueueNumber(j.queue) }}</span>
                <span class="min-w-0">
                  <span class="block truncate text-[15px] font-medium text-heading">{{ j.service }}</span>
                  <span class="block truncate text-[13px] text-muted-foreground"><span v-if="j.at" class="num">{{ bangkokTime(j.at) }} น. · </span>{{ j.therapist }}</span>
                </span>
                <span class="grid justify-items-end gap-0.5">
                  <span class="num text-[15px] font-semibold text-heading">{{ formatBaht(j.price) }}</span>
                  <span class="rounded-full px-2 text-xs font-medium" :class="j.method ? 'bg-secondary text-heading' : 'bg-pending-soft text-pending-ink'">{{ j.method || 'ยังไม่จ่าย' }}</span>
                </span>
                <ChevronRight v-if="j.method" class="size-4 text-muted-foreground" aria-hidden="true" />
                <span v-else />
              </component>
              <Button variant="ghost" size="icon-sm" class="mr-2 shrink-0" :aria-label="`แก้ไขคิว ${formatQueueNumber(j.queue)}`" @click="openEdit(j)"><Pencil /></Button>
            </li>
          </ul>
        </section>
      </div>
    </template>

    <QueueEditDialog :queue-id="editTarget?.id ?? null" :title="editTarget?.title ?? ''" @close="editTarget = null" @saved="load(true)" />
  </div>
</template>
