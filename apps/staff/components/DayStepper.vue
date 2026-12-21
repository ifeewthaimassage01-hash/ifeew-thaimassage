<script setup lang="ts">
// เลือกวันเดียว ‹ [ช่องวันที่] › (v-model = YYYY-MM-DD) · ไปอนาคตไม่ได้
import { ChevronLeft, ChevronRight } from '@lucide/vue'
import { addDays, bangkokToday } from '@ifeew/shared'

const day = defineModel<string>({ required: true })
const today = computed(() => bangkokToday())

// ค่าว่างหรือวันอนาคตจากการพิมพ์ ไม่เปลี่ยนวันที่เลือก
const typed = computed({
  get: () => day.value,
  set: (value: string) => { if (value && value <= bangkokToday()) day.value = value },
})
</script>

<template>
  <div class="flex items-center gap-2">
    <Button variant="outline" size="icon" aria-label="วันก่อนหน้า" @click="day = addDays(day, -1)"><ChevronLeft /></Button>
    <TextField v-model="typed" type="date" aria-label="วันที่" :max="today" class="min-w-0 flex-1" />
    <Button variant="outline" size="icon" aria-label="วันถัดไป" :disabled="day >= today" @click="day = addDays(day, 1)"><ChevronRight /></Button>
  </div>
</template>
