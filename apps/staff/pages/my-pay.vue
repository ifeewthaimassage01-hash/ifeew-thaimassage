<script setup lang="ts">
// รายได้ของฉัน — พนักงาน (หมอ) ดูค่าแรงรายวันของบัญชีที่ล็อกอินอยู่ (my_pay_daily: เซิร์ฟเวอร์หาพนักงานจากบัญชี)
//   ค่าแรงรวม = ค่าแรง + ประกันมือ + รายการปรับ + ทิป · ยอดของวันนี้ยังไม่จบ ติดป้าย "ประมาณการ"
import { bangkokToday, formatBaht, type TherapistPayDay } from '@ifeew/shared'

const supabase = useSupabaseClient()
const today = bangkokToday()
const month = ref(today.slice(0, 7))

const days = ref<TherapistPayDay[] | null>(null)
const loading = ref(false)
const error = ref<string | null>(null)

const range = computed(() => {
  const [y, m] = month.value.split('-').map(Number) as [number, number]
  const last = new Date(Date.UTC(y, m, 0)).getUTCDate()
  const to = `${month.value}-${String(last).padStart(2, '0')}`
  return { from: `${month.value}-01`, to: to > today ? today : to }
})

let seq = 0
async function load() {
  if (range.value.to < range.value.from) {
    days.value = []
    return
  }
  const s = ++seq
  loading.value = true
  try {
    const data = await must(supabase.rpc('my_pay_daily', { p_from: range.value.from, p_to: range.value.to }))
    if (s !== seq) return
    days.value = data as unknown as TherapistPayDay[]
    error.value = null
  } catch (e) {
    if (s === seq) error.value = errorText(e, 'โหลดรายได้ไม่สำเร็จ')
  } finally {
    if (s === seq) loading.value = false
  }
}
watch(month, load, { immediate: true })

const total = computed(() => (days.value ?? []).reduce((s, d) => s + Number(d.total), 0))
const jobCount = computed(() => (days.value ?? []).reduce((s, d) => s + Number(d.services), 0))
const monthLabel = computed(() => {
  const [y, m] = month.value.split('-').map(Number) as [number, number]
  return month.value === today.slice(0, 7)
    ? 'เดือนนี้'
    : new Date(Date.UTC(y, m - 1, 15)).toLocaleDateString('th-TH', { month: 'long', timeZone: 'UTC' })
})
</script>

<template>
  <div>
    <PageHeader title="รายได้ของฉัน" description="ค่าแรงรายวันของบัญชีนี้" />
    <div class="mx-auto grid max-w-2xl gap-5">
      <MonthSwitcher v-model="month" class="w-full sm:w-auto" />

      <Alert v-if="error" variant="destructive"><AlertDescription>{{ error }}</AlertDescription></Alert>

      <section class="rounded-xl border border-border bg-card shadow-soft" aria-labelledby="my-h">
        <div class="grid gap-1 border-b border-border px-4 py-4 sm:px-5">
          <h2 id="my-h" class="m-0 text-[15px] font-semibold text-muted-foreground">ค่าแรง{{ monthLabel }}</h2>
          <p v-if="days" class="num m-0 text-3xl leading-none font-semibold text-heading" aria-live="polite">{{ formatBaht(total) }}</p>
          <Skeleton v-else class="h-8 w-32" />
          <p v-if="days?.length" class="m-0 text-sm text-muted-foreground">
            ทำงาน <span class="num">{{ days.length }}</span> วัน · <span class="num">{{ jobCount }}</span> งาน
          </p>
        </div>

        <LoadingBar v-if="loading && days" />
        <div v-if="!days" class="grid gap-3 p-5"><Skeleton v-for="i in 3" :key="i" class="h-16" /></div>
        <p v-else-if="!days.length" class="m-0 px-4 py-10 text-center text-muted-foreground">ยังไม่มีรายได้ใน{{ monthLabel }}</p>

        <div v-else class="p-3 sm:p-4"><TherapistPayDays :days="days" :today="today" /></div>
      </section>
      <p class="m-0 -mt-2 px-1 text-sm text-muted-foreground">ค่าแรงรวม = ค่าแรง + ประกันมือ + รายการปรับ + ทิป</p>
    </div>
  </div>
</template>
