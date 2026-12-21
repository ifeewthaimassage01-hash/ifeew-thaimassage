<script setup lang="ts">
// หนึ่งแถวใน <FilterPanel>: ตัวเลือก (ป้ายมีไว้ให้โปรแกรมอ่านหน้าจอ ไม่แสดง) (SegmentedControl fill / SelectField / DateRangeFilter / ปุ่มเลื่อนวัน)
defineProps<{ label: string }>()
</script>

<template>
  <div class="flex min-w-0 flex-wrap items-center gap-2" role="group" :aria-label="label">
    <slot />
  </div>
</template>
