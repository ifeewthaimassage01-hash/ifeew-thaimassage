// ลากแล้ววางด้วย Pointer Events (เมาส์และนิ้ว — drag and drop ของ HTML ใช้บนจอสัมผัส iOS ได้ไม่แน่นอน)
//   ที่จับ: @pointerdown="start($event, id)" + class touch-none · ปลายทาง: data-drop-id="id"
//   กดค้างทั้งการ์ด: @pointerdown="hold($event, id)" — ขยับก่อนครบเวลา = เลื่อนหน้าจอตามปกติ
const EDGE = 96 // ระยะจากขอบจอที่เริ่มเลื่อนหน้าให้
const SPEED = 12
const HOLD_MS = 400
const HOLD_SLOP = 10 // นิ้วสั่นได้เท่านี้ระหว่างกดค้าง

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
  let holdTimer: ReturnType<typeof setTimeout> | undefined
  let holding = false // รอครบเวลา หรือลากด้วยการกดค้างอยู่
  let moved = false // ขยับหลังเริ่มลากแล้ว จึงเริ่มเลื่อนหน้าให้ (กดค้างใกล้ขอบจอต้องไม่เลื่อนเอง)

  function findTarget() {
    const el = document.elementFromPoint(point.value.x, point.value.y)?.closest<HTMLElement>('[data-drop-id]')
    const id = el?.dataset.dropId
    overId.value = id && dragId.value && options.canDrop(dragId.value, id) ? id : null
  }

  function autoScroll() {
    const { y } = point.value
    const dy = !moved ? 0 : y < EDGE ? -SPEED : y > window.innerHeight - EDGE ? SPEED : 0
    if (dy) {
      window.scrollBy(0, dy)
      findTarget()
    }
    frame = requestAnimationFrame(autoScroll)
  }

  function move(e: PointerEvent) {
    if (e.pointerId !== pointerId) return
    point.value = { x: e.clientX, y: e.clientY }
    const distance = Math.hypot(e.clientX - origin.x, e.clientY - origin.y)
    if (!dragId.value) {
      if (holding) {
        if (distance > HOLD_SLOP) stop() // ปัดเพื่อเลื่อนจอ ไม่ใช่กดค้าง
        return
      }
      // ขยับเกินนิดเดียวจึงนับว่าลาก กันแตะพลาด
      if (distance < 6) return
      begin()
    }
    if (distance >= 6) moved = true
    findTarget()
  }

  function begin() {
    dragId.value = pendingId
    frame = requestAnimationFrame(autoScroll)
  }

  // ปล่อยนิ้วหลังกดค้างแล้วต้องไม่นับเป็นการแตะ (ไม่งั้นหน้าต่างรายละเอียดจะเด้ง)
  function swallowClick() {
    const block = (e: Event) => {
      e.stopPropagation()
      e.preventDefault()
    }
    window.addEventListener('click', block, { capture: true, once: true })
    setTimeout(() => window.removeEventListener('click', block, { capture: true }), 0)
  }

  function stop() {
    window.removeEventListener('pointermove', move)
    window.removeEventListener('pointerup', up)
    window.removeEventListener('pointercancel', stop)
    window.removeEventListener('keydown', onKey)
    window.removeEventListener('contextmenu', onMenu, true)
    cancelAnimationFrame(frame)
    clearTimeout(holdTimer)
    holding = moved = false
    pendingId = dragId.value = overId.value = null
  }

  function up(e: PointerEvent) {
    if (e.pointerId !== pointerId) return
    const source = dragId.value
    const target = overId.value
    if (holding && source) swallowClick()
    stop()
    if (source && target) options.onDrop(source, target)
  }

  function onKey(e: KeyboardEvent) {
    if (e.key === 'Escape') stop()
  }

  // Android เปิดเมนูเมื่อกดค้าง
  function onMenu(e: Event) {
    e.preventDefault()
  }

  function listen(e: PointerEvent, id: string) {
    pointerId = e.pointerId
    pendingId = id
    origin = point.value = { x: e.clientX, y: e.clientY }
    window.addEventListener('pointermove', move)
    window.addEventListener('pointerup', up)
    window.addEventListener('pointercancel', stop)
    window.addEventListener('keydown', onKey)
  }

  function start(e: PointerEvent, id: string) {
    if (e.button !== 0) return
    stop()
    e.preventDefault() // กันลากแล้วไปคลุมข้อความ
    listen(e, id)
  }

  function hold(e: PointerEvent, id: string) {
    if (e.button !== 0) return
    // ปุ่มและลิงก์บนการ์ดใช้งานตามปกติ
    if ((e.target as Element).closest('button, a')) return
    stop()
    listen(e, id)
    holding = true
    window.addEventListener('contextmenu', onMenu, true)
    holdTimer = setTimeout(() => {
      begin()
      navigator.vibrate?.(30)
    }, HOLD_MS)
  }

  // กันจอเลื่อนระหว่างลาก — ต้องผูกไว้ก่อนเริ่มแตะ iOS จึงยอมให้ preventDefault
  const blockScroll = (e: TouchEvent) => {
    if (dragId.value && e.cancelable) e.preventDefault()
  }
  onMounted(() => window.addEventListener('touchmove', blockScroll, { passive: false }))

  onBeforeUnmount(() => {
    window.removeEventListener('touchmove', blockScroll)
    stop()
  })

  return { dragId, overId, point, start, hold }
}
