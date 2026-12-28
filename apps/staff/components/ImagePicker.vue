<script setup lang="ts">
// แนบรูป 2 ปุ่ม: ถ่ายรูป (เปิดกล้อง) · เลือกจากเครื่อง
// ต้องแยกปุ่ม เพราะ Android หลายรุ่นเปิดแค่คลังรูปเมื่อไม่ใส่ capture และเปิดแค่กล้องเมื่อใส่
import { Camera, Image as ImageIcon } from '@lucide/vue'

defineProps<{ disabled?: boolean }>()
const emit = defineEmits<{ change: [event: Event] }>()

const button = 'flex min-h-14 cursor-pointer items-center justify-center gap-2 rounded-lg border-2 border-dashed border-input px-3 py-3 text-[15px] font-medium text-heading hover:bg-muted focus-within:ring-3 focus-within:ring-ring/50'
</script>

<template>
  <div class="grid grid-cols-2 gap-2" :class="disabled && 'pointer-events-none opacity-50'">
    <label :class="button">
      <input type="file" accept="image/*" capture="environment" class="sr-only" :disabled="disabled" @change="emit('change', $event)">
      <Camera class="size-5 shrink-0 text-brand-accent" /> ถ่ายรูป
    </label>
    <label :class="button">
      <input type="file" accept="image/*" class="sr-only" :disabled="disabled" @change="emit('change', $event)">
      <ImageIcon class="size-5 shrink-0 text-brand-accent" /> เลือกจากเครื่อง
    </label>
  </div>
</template>
