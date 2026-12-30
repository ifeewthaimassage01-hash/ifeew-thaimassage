<script setup lang="ts">
// หน้าหลักของพนักงาน — รับข้อมูลทาง props (pages/index.vue เป็นคนโหลด)
//   ทักทาย → คิวตอนนี้ → คิวของฉัน → ทางลัด → รายได้วันนี้ (บัญชีที่ผูกกับหมอ) → เตียงและอุปกรณ์
import type { Component } from 'vue'
import { CalendarCheck, ChevronRight, ListOrdered, ReceiptText, UserPlus, Wallet } from '@lucide/vue'
import { bangkokToday, formatBaht, formatDuration, formatQueueNumber, queueStatusLabels, type StaffDashboard, type TherapistPayDay } from '@ifeew/shared'

const props = defineProps<{ dash: StaffDashboard | null; error: string | null; branchName?: string }>()

const supabase = useSupabaseClient()
const todayLabel = new Date().toLocaleDateString('th-TH', { weekday: 'long', day: 'numeric', month: 'long', year: 'numeric', timeZone: 'Asia/Bangkok' })

// รายได้วันนี้: บัญชีที่ไม่ได้ผูกกับหมอเรียกไม่ได้ → ไม่แสดงการ์ด (ดูรายละเอียดได้ที่ /my-pay)
const pay = ref<number | null>(null)
async function loadPay() {
  const today = bangkokToday()
  try {
    const days = (await must(supabase.rpc('my_pay_daily', { p_from: today, p_to: today }))) as unknown as TherapistPayDay[]
    pay.value = days.reduce((s, d) => s + Number(d.total), 0)
  } catch {
    pay.value = null
  }
}
watch(() => props.dash, loadPay, { immediate: true })

const stats = computed(() => [
  { label: 'รอคิว', value: props.dash ? props.dash.queue.waiting + props.dash.queue.called : null },
  { label: 'กำลังนวด', value: props.dash?.queue.in_service ?? null },
  { label: 'เสร็จแล้ว', value: props.dash?.queue.completed ?? null },
])

const links = computed<Array<{ to: string; label: string; icon: Component; count?: number }>>(() => [
  { to: '/queue', label: 'คิว', icon: ListOrdered },
  { to: '/bookings', label: 'การจอง', icon: CalendarCheck, count: props.dash?.bookings.awaiting_check_in },
  { to: '/expenses', label: 'รายจ่าย', icon: ReceiptText },
  { to: '/my-pay', label: 'รายได้ของฉัน', icon: Wallet },
])
</script>

<template>
  <div class="mx-auto grid max-w-2xl grid-cols-1 gap-4">
    <header class="grid gap-0.5">
      <h1 class="m-0 text-2xl leading-tight font-semibold">{{ branchName ?? 'หน้าหลัก' }}</h1>
      <p class="m-0 text-[15px] text-muted-foreground">{{ todayLabel }}</p>
    </header>

    <Alert v-if="error" variant="destructive"><AlertDescription>{{ error }}</AlertDescription></Alert>

    <NuxtLink
      to="/pos"
      class="flex min-h-24 items-center gap-4 rounded-2xl bg-primary p-4 text-primary-foreground no-underline shadow-soft hover:bg-primary-hover focus-visible:ring-3 focus-visible:ring-ring/60 focus-visible:outline-none"
    >
      <span class="grid size-14 shrink-0 place-items-center rounded-full bg-white/20"><UserPlus class="size-7" /></span>
      <span class="min-w-0 flex-1">
        <span class="block text-xl leading-snug font-semibold">รับลูกค้า</span>
        <span class="block text-[15px] opacity-90">ไปหน้าร้าน</span>
      </span>
      <ChevronRight class="size-6 shrink-0" />
    </NuxtLink>

    <NuxtLink to="/queue" class="grid grid-cols-3 divide-x divide-border rounded-2xl border border-border bg-card py-3 no-underline shadow-soft" aria-label="คิววันนี้">
      <span v-for="s in stats" :key="s.label" class="grid justify-items-center gap-1">
        <span class="num text-3xl leading-none font-semibold text-heading">{{ s.value ?? '–' }}</span>
        <span class="text-sm text-muted-foreground">{{ s.label }}</span>
      </span>
    </NuxtLink>

    <SectionCard v-if="dash?.my_queue.length" title="คิวของฉัน" :description="`${dash.my_queue.length} คิวที่มอบหมายให้คุณ`">
      <div class="flex flex-wrap gap-2">
        <NuxtLink
          v-for="q in dash.my_queue"
          :key="q.queue_id"
          to="/queue"
          class="flex items-center gap-3 rounded-lg border border-border bg-muted px-4 py-2.5 text-foreground no-underline hover:border-input"
        >
          <span class="num text-lg font-semibold text-heading">{{ formatQueueNumber(q.queue_number) }}</span>
          <span class="text-[15px]">{{ q.service_name }} <span class="text-muted-foreground">{{ formatDuration(q.duration_minutes) }}</span></span>
          <Badge>{{ queueStatusLabels[q.status] }}</Badge>
        </NuxtLink>
      </div>
    </SectionCard>

    <nav aria-label="ทางลัด" class="grid grid-cols-2 gap-3">
      <NuxtLink
        v-for="l in links"
        :key="l.to"
        :to="l.to"
        class="relative grid justify-items-center gap-2 rounded-2xl border border-border bg-card p-4 no-underline shadow-soft hover:border-input hover:bg-muted focus-visible:ring-3 focus-visible:ring-ring/60 focus-visible:outline-none"
      >
        <span class="grid size-12 place-items-center rounded-full bg-secondary text-primary"><component :is="l.icon" class="size-6" /></span>
        <span class="text-[15px] font-semibold text-heading">{{ l.label }}</span>
        <Badge v-if="l.count" class="num absolute top-2 right-2">{{ l.count }}</Badge>
      </NuxtLink>
    </nav>

    <NuxtLink v-if="pay !== null" to="/my-pay" class="flex items-center justify-between gap-3 rounded-2xl border border-border bg-card p-4 no-underline shadow-soft">
      <span class="text-[15px] text-muted-foreground">รายได้วันนี้ (ประมาณการ)</span>
      <span class="num text-2xl font-semibold text-heading">{{ formatBaht(pay) }}</span>
    </NuxtLink>

    <ResourceGrid v-if="dash || !error" :resources="dash?.resources ?? null" :loading="!dash" />
  </div>
</template>
