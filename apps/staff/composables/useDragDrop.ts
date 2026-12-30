// ลากแล้ววางด้วย Pointer Events (เมาส์และนิ้ว — drag and drop ของ HTML ใช้บนจอสัมผัส iOS ได้ไม่แน่นอน)
//   ที่จับ: @pointerdown="start($event, id)" + class touch-none · ปลายทาง: data-drop-id="id"
const EDGE = 96 // ระยะจากขอบจอที่เริ่มเลื่อนหน้าให้
const SPEED = 12

export function useDragDrop(options: {
  canDrop: (sourceId: string, targetId: string) => boolean
  onDrop: (sourceId: string, targetId: string) => void
}) {
  const dragId = ref<string | null>(null)
  const overId = ref<string | null>(null)
  const point = ref({ x: 0, y: 0 })
  let pointerId = 0
  let origin = { x: 0, y: 0 }
  let pendingId: string | null = null
  let frame = 0

  function findTarget() {
    const el = document.elementFromPoint(point.value.x, point.value.y)?.closest<HTMLElement>('[data-drop-id]')
    const id = el?.dataset.dropId
    overId.value = id && dragId.value && options.canDrop(dragId.value, id) ? id : null
  }

  function autoScroll() {
    const { y } = point.value
    const dy = y < EDGE ? -SPEED : y > window.innerHeight - EDGE ? SPEED : 0
    if (dy) {
      window.scrollBy(0, dy)
      findTarget()
    }
    frame = requestAnimationFrame(autoScroll)
  }

  function move(e: PointerEvent) {
    if (e.pointerId !== pointerId) return
    point.value = { x: e.clientX, y: e.clientY }
    if (!dragId.value) {
      // ขยับเกินนิดเดียวจึงนับว่าลาก กันแตะพลาด
      if (Math.hypot(e.clientX - origin.x, e.clientY - origin.y) < 6) return
      dragId.value = pendingId
      frame = requestAnimationFrame(autoScroll)
    }
    findTarget()
  }

  function stop() {
    window.removeEventListener('pointermove', move)
    window.removeEventListener('pointerup', up)
    window.removeEventListener('pointercancel', stop)
    window.removeEventListener('keydown', onKey)
    cancelAnimationFrame(frame)
    pendingId = dragId.value = overId.value = null
  }

  function up(e: PointerEvent) {
    if (e.pointerId !== pointerId) return
    const source = dragId.value
    const target = overId.value
    stop()
    if (source && target) options.onDrop(source, target)
  }

  function onKey(e: KeyboardEvent) {
    if (e.key === 'Escape') stop()
  }

  function start(e: PointerEvent, id: string) {
    if (e.button !== 0) return
    stop()
    e.preventDefault() // กันลากแล้วไปคลุมข้อความ
    pointerId = e.pointerId
    pendingId = id
    origin = point.value = { x: e.clientX, y: e.clientY }
    window.addEventListener('pointermove', move)
    window.addEventListener('pointerup', up)
    window.addEventListener('pointercancel', stop)
    window.addEventListener('keydown', onKey)
  }

  onBeforeUnmount(stop)

  return { dragId, overId, point, start }
}
