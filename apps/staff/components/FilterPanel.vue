<script setup lang="ts">
// ตัวกรองของหน้าแบบกะทัดรัด: ไม่มีกรอบ ใส่ <FilterRow label="…"> ทีละแถว
defineProps<{ label?: string }>()
</script>

<template>
  <section class="mb-3 grid gap-2" :aria-label="label ?? 'ตัวกรอง'">
    <slot />
  </section>
</template>
