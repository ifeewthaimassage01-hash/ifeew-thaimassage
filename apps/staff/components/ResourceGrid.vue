<script setup lang="ts">
// เตียงและอุปกรณ์ตอนนี้ แบบตาราง (grid) — ใช้ในแดชบอร์ดและหน้าร้าน (POS)
// แต่ละช่อง: ชื่อ · ว่างกี่ตัวจากทั้งหมด (ตัวใหญ่) · แถบการใช้งาน · ซ่อมบำรุง/ปิดใช้งาน
import type { StaffDashboard } from '@ifeew/shared'

defineProps<{ resources: StaffDashboard['resources'] | null; loading?: boolean }>()

const free = (r: StaffDashboard['resources'][number]) => Math.max(0, r.total - r.in_use)
</script>

<template>
  <section class="rounded-xl border border-border bg-card p-3 shadow-soft sm:p-4" aria-labelledby="res-grid-h">
    <h2 id="res-grid-h" class="m-0 mb-2 text-sm font-semibold">เตียงและอุปกรณ์ตอนนี้</h2>

    <div v-if="!resources && loading" class="grid grid-cols-[repeat(auto-fill,minmax(min(5.25rem,100%),1fr))] gap-2">
      <Skeleton v-for="n in 3" :key="n" class="h-16 rounded-lg" />
    </div>
    <p v-else-if="!resources?.length" class="m-0 py-4 text-center text-sm text-muted-foreground">ยังไม่ได้ตั้งค่าเตียงและอุปกรณ์</p>
    <ul v-else class="m-0 grid list-none grid-cols-[repeat(auto-fill,minmax(min(5.25rem,100%),1fr))] gap-2 p-0">
      <li
        v-for="r in resources"
        :key="r.resource_type_id"
        class="grid content-between gap-1 rounded-lg border px-2 py-1.5"
        :class="r.status !== 'ACTIVE' ? 'border-danger/40 bg-danger-soft/40' : free(r) > 0 ? 'border-border bg-muted/40' : 'border-pending-ink/30 bg-pending-soft/50'"
      >
        <span class="truncate text-xs font-medium text-heading" :title="r.name">{{ r.name }}</span>

        <template v-if="r.status !== 'ACTIVE'">
          <p class="m-0 text-xs font-semibold text-danger-ink">{{ r.status === 'MAINTENANCE' ? 'ซ่อมบำรุง' : 'ปิดใช้งาน' }}</p>
        </template>
        <template v-else>
          <p class="m-0 flex items-baseline gap-1" :class="free(r) > 0 ? 'text-success-ink' : 'text-pending-ink'">
            <span class="text-[11px]">{{ free(r) > 0 ? 'ว่าง' : 'เต็ม' }}</span>
            <span class="num text-lg leading-none font-semibold">{{ free(r) }}</span>
            <span class="num text-xs text-muted-foreground">/ {{ r.total }}</span>
          </p>
          <span class="block h-1 overflow-hidden rounded-full bg-card" role="img" :aria-label="`ใช้อยู่ ${r.in_use} จาก ${r.total}`">
            <span class="block h-full rounded-full bg-brand-accent" :style="{ width: `${r.total ? Math.min(100, (r.in_use / r.total) * 100) : 0}%` }" />
          </span>
        </template>
      </li>
    </ul>
  </section>
</template>
