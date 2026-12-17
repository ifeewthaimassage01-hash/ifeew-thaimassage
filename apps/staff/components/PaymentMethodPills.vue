<script setup lang="ts">
// ป้ายวิธีจ่าย: เงินสดเขียว · โอน/QR สีไม้สัก · อื่น ๆ เทา — แยกด้วยสี + ไอคอน + ข้อความ (ไม่พึ่งสีอย่างเดียว)
// method = "เงินสด" หรือ "เงินสด + โอน" (บิลแบ่งจ่าย)
import { ArrowLeftRight, Banknote, QrCode, Wallet } from '@lucide/vue'
import type { Component } from 'vue'

const props = defineProps<{ method?: string | null }>()

const styles: Record<string, { icon: Component; cls: string }> = {
  'เงินสด': { icon: Banknote, cls: 'bg-success-soft text-success-ink' },
  'โอน': { icon: ArrowLeftRight, cls: 'bg-secondary text-secondary-foreground' },
  'QR': { icon: QrCode, cls: 'bg-secondary text-secondary-foreground' },
}
const pills = computed(() =>
  (props.method ?? '').split(' + ').filter(Boolean).map((label) => ({ label, ...(styles[label] ?? { icon: Wallet, cls: 'bg-muted text-muted-foreground' }) })),
)
</script>

<template>
  <span v-for="m in pills" :key="m.label" class="inline-flex items-center gap-1 rounded-full px-2 py-0.5 text-[12px] font-medium" :class="m.cls">
    <component :is="m.icon" class="size-3.5" aria-hidden="true" />{{ m.label }}
  </span>
</template>
