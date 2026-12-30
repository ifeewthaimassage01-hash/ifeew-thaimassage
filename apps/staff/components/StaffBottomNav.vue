<script setup lang="ts">
import type { Component } from 'vue'
import { CalendarCheck, LayoutDashboard, ListOrdered, House, ReceiptText, Store, Wallet } from '@lucide/vue'

// แถบเมนูล่างสำหรับมือถือ (<768) — ทางลัดงานประจำวันที่ใช้บ่อย
//   เจ้าของร้าน 5 ช่อง (มีแดชบอร์ด) · พนักงาน 6 ช่อง (มีหน้าหลักและรายได้ของฉัน)
const route = useRoute()
const { isOwner } = useAccess()

type Item = { to: string; label: string; icon: Component; also?: string[]; exact?: boolean }
const daily: Item[] = [
  { to: '/pos', label: 'หน้าร้าน', icon: Store },
  { to: '/queue', label: 'คิว', icon: ListOrdered, also: ['/checkout'] },
  { to: '/bookings', label: 'การจอง', icon: CalendarCheck },
]
const expenses: Item = { to: '/expenses', label: 'รายจ่าย', icon: ReceiptText }
const myPay: Item = { to: '/my-pay', label: 'รายได้', icon: Wallet }
const items = computed<Item[]>(() =>
  isOwner.value
    ? [{ to: '/', label: 'แดชบอร์ด', icon: LayoutDashboard, exact: true }, ...daily, expenses]
    : [{ to: '/', label: 'หน้าหลัก', icon: House, exact: true }, ...daily, expenses, myPay],
)

// จำนวนช่องเท่าจำนวนเมนูเสมอ (เขียนชื่อคลาสเต็มให้ Tailwind หาเจอ)
const COLS: Record<number, string> = { 3: 'grid-cols-3', 4: 'grid-cols-4', 5: 'grid-cols-5', 6: 'grid-cols-6' }

const isActive = (i: Item) =>
  i.exact ? route.path === i.to : [i.to, ...(i.also ?? [])].some((p) => route.path === p || route.path.startsWith(`${p}/`))
</script>

<template>
  <!-- ตอน active: ไอคอนลอยขึ้นเหนือแถบเป็นวงกลมสีหลัก + เงาเรือง (ตามภาพอ้างอิง) -->
  <nav
    aria-label="เมนูลัด"
    class="fixed inset-x-0 bottom-0 z-40 rounded-t-3xl bg-card pb-[env(safe-area-inset-bottom)] shadow-[0_-6px_24px_-8px_rgb(74_55_40/0.18)] md:hidden"
  >
    <ul class="m-0 grid h-[68px] list-none p-0" :class="COLS[items.length] ?? 'grid-cols-6'">
      <li v-for="item in items" :key="item.to" class="min-w-0">
        <NuxtLink
          :to="item.to"
          :aria-current="isActive(item) ? 'page' : undefined"
          class="group flex h-full flex-col items-center justify-end gap-1.5 px-1 pb-3 no-underline focus-visible:outline-none"
          :class="isActive(item) ? 'text-primary' : 'text-muted-foreground hover:text-heading'"
        >
          <span
            class="grid place-items-center rounded-full transition-all duration-300 ease-out group-focus-visible:ring-3 group-focus-visible:ring-ring/50"
            :class="
              isActive(item)
                ? 'size-12 -translate-y-3 bg-primary text-primary-foreground shadow-[0_4px_10px_-2px_rgb(147_112_79/0.4)] ring-4 ring-card'
                : 'size-7'
            "
          >
            <component :is="item.icon" :class="isActive(item) ? 'size-[22px]' : 'size-5'" :stroke-width="isActive(item) ? 2 : 1.75" />
          </span>
          <span
            class="max-w-full truncate text-xs leading-none transition-all duration-300"
            :class="isActive(item) ? '-mt-3 font-medium text-primary' : ''"
          >{{ item.label }}</span>
        </NuxtLink>
      </li>
    </ul>
  </nav>
</template>
