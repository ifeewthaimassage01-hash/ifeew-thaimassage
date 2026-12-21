<script setup lang="ts">
// เลือกวัน/สัปดาห์ (v-model = วันที่ YYYY-MM-DD ที่เลือก) · ไปอนาคตไม่ได้
// รายวัน = DayStepper (ลูกศร + ช่องวันที่) · รายสัปดาห์ = แถบ 4 สัปดาห์
import { ChevronLeft, ChevronRight } from '@lucide/vue'
import { addDays, bangkokToday, mondayOf } from '@ifeew/shared'

defineProps<{ unit: 'DAY' | 'WEEK' }>()
const picked = defineModel<string>({ required: true })
const today = bangkokToday()

const thai = (d: string, options: Intl.DateTimeFormatOptions) =>
  new Date(`${d}T00:00:00Z`).toLocaleDateString('th-TH', { ...options, timeZone: 'UTC' })

// ชุดช่องยึดกับสัปดาห์นี้ เพื่อให้แตะเลือกในชุดเดิมแล้วแถบไม่เลื่อน
const weeks = computed(() => {
  const last = mondayOf(today)
  const current = mondayOf(picked.value)
  const back = Math.round((Date.parse(last) - Date.parse(current)) / (7 * 86_400_000))
  const end = addDays(last, -Math.floor(back / 4) * 28)
  return Array.from({ length: 4 }, (_, i) => {
    const start = addDays(end, (i - 3) * 7)
    const sunday = addDays(start, 6)
    return {
      start,
      top: thai(sunday, { month: 'short' }),
      main: `${Number(start.slice(8))}–${Number(sunday.slice(8))}`,
      full: `${thai(start, { dateStyle: 'medium' })} ถึง ${thai(sunday, { dateStyle: 'medium' })}`,
      selected: start === current,
    }
  })
})

function shift(delta: number) {
  const next = addDays(picked.value, delta * 7)
  picked.value = next > today ? today : next
}
</script>

<template>
  <DayStepper v-if="unit === 'DAY'" v-model="picked" />

  <div v-else class="grid gap-3">
    <div class="flex items-center justify-between gap-2">
      <Button variant="ghost" size="icon-sm" aria-label="สัปดาห์ก่อนหน้า" @click="shift(-1)"><ChevronLeft /></Button>
      <span class="text-sm font-medium text-heading">{{ thai(picked, { month: 'long', year: 'numeric' }) }}</span>
      <Button variant="ghost" size="icon-sm" aria-label="สัปดาห์ถัดไป" :disabled="mondayOf(picked) >= mondayOf(today)" @click="shift(1)"><ChevronRight /></Button>
    </div>
    <div class="grid grid-cols-4 gap-1">
      <button
        v-for="c in weeks"
        :key="c.start"
        type="button"
        class="grid cursor-pointer justify-items-center gap-1 rounded-lg border-0 bg-transparent py-1.5 focus-visible:outline-2 focus-visible:outline-ring"
        :aria-label="c.full"
        :aria-pressed="c.selected"
        @click="picked = c.start"
      >
        <span class="text-[13px]" :class="c.selected ? 'font-semibold text-heading' : 'text-muted-foreground'">{{ c.top }}</span>
        <span
          class="num grid h-10 min-w-10 place-items-center rounded-full px-2 text-[17px]"
          :class="c.selected ? 'bg-primary font-semibold text-primary-foreground' : 'text-foreground'"
        >{{ c.main }}</span>
      </button>
    </div>
  </div>
</template>
