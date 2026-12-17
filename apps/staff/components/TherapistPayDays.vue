<script setup lang="ts">
// ค่าแรงรายวันของหมอ (ใช้ทั้งหน้า "รายได้ของฉัน" และหน้าต่างรายวันในรายงานหมอ)
//   การ์ดต่อวัน: หัว = วัน + จำนวนงาน | ยอดรวมของวัน · รายการ: เวลา | บริการ + วิธีจ่าย | ค่ามือ
//   ประกันมือ/ปรับ/ทิป ขึ้นเป็นบรรทัดสรุปท้ายการ์ด แยกจากงาน
import { formatBaht, formatDuration, type TherapistPayDay } from '@ifeew/shared'

defineProps<{ days: TherapistPayDay[]; today?: string }>()

const dayLabel = (d: string) =>
  new Date(`${d}T00:00:00+07:00`).toLocaleDateString('th-TH', { weekday: 'short', day: 'numeric', month: 'short', timeZone: 'Asia/Bangkok' })
</script>

<template>
  <div class="grid gap-3">
    <section v-for="d in days" :key="d.date" class="overflow-hidden rounded-lg border border-border">
      <header class="flex items-start justify-between gap-3 bg-muted/60 px-4 py-2.5">
        <div class="grid">
          <span class="font-medium text-heading">{{ dayLabel(d.date) }}</span>
          <span class="text-[13px] text-muted-foreground">
            <template v-if="d.jobs.length"><span class="num">{{ d.jobs.length }}</span> งาน</template>
            <template v-else>ไม่มีงาน</template>
            <span v-if="d.date === today" class="ml-1.5 text-brand-accent">· ประมาณการ ยังไม่จบวัน</span>
          </span>
        </div>
        <span class="num text-lg leading-tight font-semibold text-heading">{{ formatBaht(Number(d.total)) }}</span>
      </header>

      <ul v-if="d.jobs.length" class="m-0 grid list-none divide-y divide-border p-0">
        <li v-for="(j, i) in d.jobs" :key="i" class="grid grid-cols-[3rem_minmax(0,1fr)_auto] gap-x-3 px-4 py-2.5">
          <span class="num pt-0.5 text-sm text-muted-foreground">{{ j.time ?? '–' }}</span>
          <div class="min-w-0">
            <p class="m-0 leading-snug text-heading">{{ j.service_name }} {{ formatDuration(j.minutes) }}</p>
            <p v-if="j.method || j.handover" class="m-0 mt-1 flex flex-wrap items-center gap-x-2 gap-y-1 text-sm text-muted-foreground">
              <PaymentMethodPills :method="j.method" />
              <span v-if="j.handover">ส่งต่อ</span>
            </p>
          </div>
          <span class="num pt-0.5 text-right font-medium text-heading">{{ formatBaht(Number(j.fee)) }}</span>
        </li>
      </ul>

      <dl v-if="Number(d.guarantee) > 0 || Number(d.adjustments) !== 0 || Number(d.tips) > 0" class="m-0 grid gap-1 border-t border-border bg-muted/30 px-4 py-2.5 text-sm">
        <div v-if="Number(d.guarantee) > 0" class="flex justify-between gap-3">
          <dt>ประกันมือ<span v-if="d.guarantee_base" class="text-muted-foreground"> · เติมให้ครบ {{ formatBaht(Number(d.guarantee_base)) }}</span></dt>
          <dd class="num m-0">{{ formatBaht(Number(d.guarantee)) }}</dd>
        </div>
        <div v-if="Number(d.adjustments) !== 0" class="flex justify-between gap-3">
          <dt>ปรับ</dt><dd class="num m-0">{{ formatBaht(Number(d.adjustments)) }}</dd>
        </div>
        <div v-if="Number(d.tips) > 0" class="flex justify-between gap-3 text-success-ink">
          <dt>ทิป</dt><dd class="num m-0">{{ formatBaht(Number(d.tips)) }}</dd>
        </div>
      </dl>
    </section>
  </div>
</template>
