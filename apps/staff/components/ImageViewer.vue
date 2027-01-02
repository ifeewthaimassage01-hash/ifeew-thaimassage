<script setup lang="ts">
// รูปเต็มในหน้าเดิม (ไม่เปิดแท็บใหม่) · url = null คือกำลังโหลด
// หลายรูป: ส่ง url เป็น array แล้วกด ‹ › เลื่อนดู
// ซูม: แตะรูป, ปุ่ม − +, หรือถ่างสองนิ้ว · ซูมแล้วเลื่อนดูส่วนอื่นได้
import { ChevronLeft, ChevronRight, Minus, Plus } from '@lucide/vue'

const props = defineProps<{ open: boolean; title: string; note?: string; url: string | string[] | null; failed?: boolean }>()
const emit = defineEmits<{ close: [] }>()

const MAX = 5
const zoom = ref(1)
const box = ref<HTMLElement | null>(null)
const urls = computed(() => (Array.isArray(props.url) ? props.url : props.url ? [props.url] : []))
const index = ref(0)
const current = computed(() => urls.value[index.value] ?? null)
watch(() => [props.open, props.url], () => (index.value = 0))
watch(() => [props.open, current.value], () => (zoom.value = 1))

// คงจุดกึ่งกลางที่กำลังดูอยู่ไว้หลังเปลี่ยนขนาด
async function setZoom(next: number) {
  const el = box.value
  const to = Math.min(MAX, Math.max(1, next))
  if (!el || to === zoom.value) return
  const cx = (el.scrollLeft + el.clientWidth / 2) / el.scrollWidth
  const cy = (el.scrollTop + el.clientHeight / 2) / el.scrollHeight
  zoom.value = to
  await nextTick()
  el.scrollLeft = cx * el.scrollWidth - el.clientWidth / 2
  el.scrollTop = cy * el.scrollHeight - el.clientHeight / 2
}

let pinch: { distance: number; zoom: number } | null = null
const spread = (t: TouchList) => Math.hypot(t[0]!.clientX - t[1]!.clientX, t[0]!.clientY - t[1]!.clientY)
function onTouchStart(e: TouchEvent) {
  if (e.touches.length === 2) pinch = { distance: spread(e.touches), zoom: zoom.value }
}
function onTouchMove(e: TouchEvent) {
  if (pinch && e.touches.length === 2) setZoom((pinch.zoom * spread(e.touches)) / pinch.distance)
}
function onTouchEnd(e: TouchEvent) {
  if (e.touches.length < 2) pinch = null
}
</script>

<template>
  <Dialog :open="open" @update:open="(v) => !v && emit('close')">
    <DialogContent class="max-h-[94dvh] grid-cols-1 overflow-y-auto gap-3 p-4 sm:max-w-2xl">
      <DialogHeader>
        <DialogTitle>{{ title }}</DialogTitle>
        <DialogDescription>{{ note }}</DialogDescription>
      </DialogHeader>
      <div
        ref="box"
        class="flex h-[58dvh] touch-pan-x touch-pan-y overflow-auto rounded-lg bg-muted"
        @touchstart.passive="onTouchStart"
        @touchmove.passive="onTouchMove"
        @touchend.passive="onTouchEnd"
      >
        <img
          v-if="current"
          :src="current"
          :alt="`${title} ${note ?? ''}`"
          class="m-auto max-h-none max-w-none shrink-0 object-contain"
          :class="zoom > 1 ? 'cursor-zoom-out' : 'cursor-zoom-in'"
          :style="{ width: `${zoom * 100}%`, height: `${zoom * 100}%` }"
          @click="setZoom(zoom > 1 ? 1 : 2.5)"
        >
        <p v-else class="m-auto text-sm" :class="failed ? 'text-danger-ink' : 'text-muted-foreground'">{{ failed ? 'เปิดรูปไม่สำเร็จ' : 'กำลังโหลด…' }}</p>
      </div>
      <div v-if="urls.length > 1" class="flex items-center justify-center gap-3">
        <Button variant="outline" size="icon" aria-label="รูปก่อนหน้า" :disabled="index === 0" @click="index--"><ChevronLeft /></Button>
        <span class="num text-sm text-heading">รูปที่ {{ index + 1 }} จาก {{ urls.length }}</span>
        <Button variant="outline" size="icon" aria-label="รูปถัดไป" :disabled="index >= urls.length - 1" @click="index++"><ChevronRight /></Button>
      </div>
      <DialogFooter class="flex-row items-center justify-between gap-2 sm:justify-between">
        <div class="flex items-center gap-1" role="group" aria-label="ซูมรูป">
          <Button variant="outline" size="icon" aria-label="ซูมออก" :disabled="!current || zoom <= 1" @click="setZoom(zoom - 0.75)"><Minus /></Button>
          <span class="num w-14 text-center text-sm text-heading">{{ Math.round(zoom * 100) }}%</span>
          <Button variant="outline" size="icon" aria-label="ซูมเข้า" :disabled="!current || zoom >= MAX" @click="setZoom(zoom + 0.75)"><Plus /></Button>
        </div>
        <Button variant="outline" @click="emit('close')">ปิด</Button>
      </DialogFooter>
    </DialogContent>
  </Dialog>
</template>
