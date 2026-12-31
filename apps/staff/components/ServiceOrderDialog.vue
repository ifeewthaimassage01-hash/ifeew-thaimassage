<script setup lang="ts">
// OWNER: จัดลำดับหมวดหมู่และบริการเอง (ลากที่จุดจับ หรือกดลูกศร) → บันทึกเป็น sort_order
// ลำดับนี้ใช้กับหน้ารับลูกค้า คิว จอง และเว็บลูกค้า (migration 108) · ย้ายข้ามหมวดให้แก้ที่ตัวบริการ
import { ChevronDown, ChevronUp, GripVertical } from '@lucide/vue'
import type { Tables } from '@ifeew/shared'

type Item = { id: string; name: string; sort_order: number }
type Group = Item & { services: Item[] }

const props = defineProps<{ categories: Tables<'service_categories'>[]; services: Tables<'services'>[] }>()
const open = defineModel<boolean>('open', { required: true })
const emit = defineEmits<{ saved: [] }>()
const supabase = useSupabaseClient()

const groups = ref<Group[]>([])
const saving = ref(false)
const error = ref<string | null>(null)
const scroller = ref<HTMLElement | null>(null)
const moved = ref<string | null>(null) // รายการที่เพิ่งกดย้าย (ตีกรอบให้ตามเจอ)

// คัดลอกตอนเปิด: กดยกเลิก = ไม่มีอะไรเปลี่ยน
watch(open, (isOpen) => {
  if (!isOpen) return
  error.value = null
  moved.value = null
  const pick = (x: Item): Item => ({ id: x.id, name: x.name, sort_order: x.sort_order })
  groups.value = props.categories.map((c) => ({ ...pick(c), services: props.services.filter((s) => s.category_id === c.id).map(pick) }))
}, { immediate: true })

function move(list: Item[], from: number, to: number) {
  if (to < 0 || to >= list.length || to === from) return
  list.splice(to, 0, ...list.splice(from, 1))
}

// กดลูกศร: เลื่อนจอตามรายการที่ย้าย ให้ปุ่มที่กดอยู่ตำแหน่งเดิมบนจอ กดซ้ำได้เลย
async function step(e: MouseEvent, list: Item[], from: number, to: number) {
  const button = e.currentTarget as HTMLElement
  const before = button.getBoundingClientRect().top
  moved.value = list[from]!.id
  move(list, from, to)
  await nextTick()
  scroller.value?.scrollBy(0, button.getBoundingClientRect().top - before)
  // ถึงหัว/ท้ายแล้วปุ่มนี้ถูกปิด → ย้ายโฟกัสไปปุ่มอีกทิศ
  if ((button as HTMLButtonElement).disabled) button.parentElement?.querySelector<HTMLElement>('[data-step]:not(:disabled)')?.focus()
  else button.focus({ preventScroll: true })
}

// ลาก: ฟังที่ window เพราะแถวถูกย้ายใน DOM ระหว่างลาก (pointer capture จะหลุด)
let stop: (() => void) | null = null
// การ์ดลอยที่ตามนิ้วระหว่างลาก (ตัวจริงในลิสต์กลายเป็นช่องเส้นประ = ตำแหน่งที่จะวาง)
const drag = ref<{ id: string; name: string; note: string; x: number; y: number; dx: number; dy: number; width: number } | null>(null)
// เลขลำดับปัจจุบันของรายการที่ลากอยู่ (เปลี่ยนตามตำแหน่งที่จะวาง)
const dragNo = computed(() => {
  const id = drag.value?.id
  for (const [gi, g] of groups.value.entries()) {
    if (g.id === id) return gi + 1
    const i = g.services.findIndex((x) => x.id === id)
    if (i >= 0) return i + 1
  }
  return 0
})
function startDrag(e: PointerEvent, list: Item[], key: string, id: string) {
  e.preventDefault()
  stop?.()
  const row = (e.currentTarget as HTMLElement).closest<HTMLElement>('[data-list]')!.getBoundingClientRect()
  const item = list.find((x) => x.id === id)!
  const count = (item as Partial<Group>).services?.length
  drag.value = {
    id, name: item.name, note: count === undefined ? '' : `${count} บริการ`,
    x: e.clientX, y: e.clientY, dx: e.clientX - row.left, dy: e.clientY - row.top, width: row.width,
  }
  moved.value = null
  const onMove = (ev: PointerEvent) => {
    drag.value = { ...drag.value!, x: ev.clientX, y: ev.clientY }
    const box = scroller.value?.getBoundingClientRect()
    if (box && ev.clientY < box.top + 48) scroller.value!.scrollBy(0, -12)
    if (box && ev.clientY > box.bottom - 48) scroller.value!.scrollBy(0, 12)
    const over = document.elementFromPoint(ev.clientX, ev.clientY)?.closest<HTMLElement>(`[data-list="${key}"]`)
    if (over) move(list, list.findIndex((x) => x.id === id), Number(over.dataset.index))
  }
  const end = () => {
    window.removeEventListener('pointermove', onMove)
    window.removeEventListener('pointerup', end)
    window.removeEventListener('pointercancel', end)
    stop = null
    drag.value = null
    moved.value = id
  }
  window.addEventListener('pointermove', onMove)
  window.addEventListener('pointerup', end)
  window.addEventListener('pointercancel', end)
  stop = end
}
onBeforeUnmount(() => stop?.())

async function save() {
  saving.value = true
  error.value = null
  try {
    // เลขหมวด 1..n · เลขบริการเรียงต่อกันข้ามหมวด · บันทึกเฉพาะที่เปลี่ยน
    const cats = groups.value.map((g, i) => ({ id: g.id, was: g.sort_order, now: i + 1 }))
    const svcs = groups.value.flatMap((g) => g.services).map((s, i) => ({ id: s.id, was: s.sort_order, now: i + 1 }))
    const write = async (table: 'service_categories' | 'services', rows: typeof cats) => {
      for (const r of rows.filter((x) => x.was !== x.now)) {
        // RLS บล็อก update จะไม่มี error แต่ได้ผลว่าง
        const done = await must(supabase.from(table).update({ sort_order: r.now }).eq('id', r.id).select('id'))
        if (!done?.length) throw new Error('บันทึกลำดับไม่สำเร็จ (ไม่มีสิทธิ์)')
      }
    }
    await write('service_categories', cats)
    await write('services', svcs)
    open.value = false
    emit('saved')
  } catch (e) {
    error.value = errorText(e, 'บันทึกลำดับไม่สำเร็จ')
  } finally {
    saving.value = false
  }
}
</script>

<template>
  <Dialog v-model:open="open">
    <DialogContent class="max-h-[90dvh] grid-rows-[auto_minmax(0,1fr)_auto] sm:max-w-lg">
      <DialogHeader>
        <DialogTitle>จัดลำดับ</DialogTitle>
        <DialogDescription>ลากที่จุดจับ หรือกดลูกศร แล้วกดบันทึก</DialogDescription>
      </DialogHeader>
      <div ref="scroller" class="-mx-6 grid content-start gap-3 overflow-y-auto px-6">
        <Alert v-if="error" variant="destructive"><AlertDescription>{{ error }}</AlertDescription></Alert>
        <section
          v-for="(g, gi) in groups" :key="g.id" data-list="categories" :data-index="gi"
          class="rounded-lg border bg-muted/40 p-2" :class="drag?.id === g.id ? 'border-dashed border-brand-accent opacity-40' : moved === g.id ? 'border-brand-accent' : 'border-border'"
        >
          <div class="flex items-center gap-1">
            <button type="button" class="grid size-10 shrink-0 cursor-grab touch-none place-items-center text-muted-foreground" :aria-label="`ลากย้ายหมวด ${g.name}`" @pointerdown="startDrag($event, groups, 'categories', g.id)"><GripVertical class="size-4" /></button>
            <span class="num grid size-6 shrink-0 place-items-center rounded-full bg-primary text-xs font-semibold text-primary-foreground">{{ gi + 1 }}</span>
            <h3 class="m-0 min-w-0 flex-1 truncate text-[15px] font-semibold text-heading">{{ g.name }}</h3>
            <Button variant="ghost" size="icon-sm" :disabled="gi === 0" :aria-label="`เลื่อนหมวด ${g.name} ขึ้น`" data-step @click="step($event, groups, gi, gi - 1)"><ChevronUp /></Button>
            <Button variant="ghost" size="icon-sm" :disabled="gi === groups.length - 1" :aria-label="`เลื่อนหมวด ${g.name} ลง`" data-step @click="step($event, groups, gi, gi + 1)"><ChevronDown /></Button>
          </div>
          <ul class="m-0 mt-1 grid list-none gap-1 p-0">
            <li
              v-for="(s, i) in g.services" :key="s.id" :data-list="g.id" :data-index="i"
              class="flex items-center gap-1 rounded-md border bg-card pr-1" :class="drag?.id === s.id ? 'border-dashed border-brand-accent opacity-40' : moved === s.id ? 'border-brand-accent' : 'border-border'"
            >
              <button type="button" class="grid size-10 shrink-0 cursor-grab touch-none place-items-center text-muted-foreground" :aria-label="`ลากย้าย ${s.name}`" @pointerdown="startDrag($event, g.services, g.id, s.id)"><GripVertical class="size-4" /></button>
              <span class="num grid size-6 shrink-0 place-items-center rounded-full bg-muted text-xs font-semibold text-heading">{{ i + 1 }}</span>
              <span class="min-w-0 flex-1 text-sm">{{ s.name }}</span>
              <Button variant="ghost" size="icon-sm" :disabled="i === 0" :aria-label="`เลื่อน ${s.name} ขึ้น`" data-step @click="step($event, g.services, i, i - 1)"><ChevronUp /></Button>
              <Button variant="ghost" size="icon-sm" :disabled="i === g.services.length - 1" :aria-label="`เลื่อน ${s.name} ลง`" data-step @click="step($event, g.services, i, i + 1)"><ChevronDown /></Button>
            </li>
          </ul>
        </section>
      </div>
      <!-- ย้ายไป body: ใน DialogContent มี transform ทำให้ fixed เพี้ยน -->
      <Teleport to="body">
        <div
          v-if="drag" aria-hidden="true"
          class="pointer-events-none fixed top-0 left-0 z-100 flex min-h-12 items-center gap-1 rounded-lg border border-brand-accent bg-card pr-3 shadow-2xl"
          :style="{ width: `${drag.width}px`, transform: `translate(${drag.x - drag.dx}px, ${drag.y - drag.dy}px) scale(1.04) rotate(1deg)` }"
        >
          <span class="grid size-10 shrink-0 place-items-center text-brand-accent"><GripVertical class="size-4" /></span>
          <span class="num grid size-6 shrink-0 place-items-center rounded-full bg-primary text-xs font-semibold text-primary-foreground">{{ dragNo }}</span>
          <span class="min-w-0 flex-1 text-sm font-medium text-heading">{{ drag.name }}</span>
          <span v-if="drag.note" class="shrink-0 text-xs text-muted-foreground">{{ drag.note }}</span>
        </div>
      </Teleport>
      <DialogFooter class="gap-2">
        <Button variant="outline" @click="open = false">ยกเลิก</Button>
        <Button :disabled="saving" @click="save">{{ saving ? 'กำลังบันทึก…' : 'บันทึกลำดับ' }}</Button>
      </DialogFooter>
    </DialogContent>
  </Dialog>
</template>
