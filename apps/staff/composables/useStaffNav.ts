import type { Component } from 'vue'
import {
  BedDouble,
  Building2,
  CalendarCheck,
  ClipboardList,
  ChartColumn,
  FileChartColumn,
  FileText,
  House,
  LayoutDashboard,
  ListOrdered,
  MessageCircle,
  KeyRound,
  ReceiptText,
  Settings,
  Sparkles,
  Store,
  UserCog,
  UserCheck,
  Wallet,
} from '@lucide/vue'

export interface StaffNavItem {
  to: string
  label: string
  icon: Component
  /** จับคู่ path แบบตรงตัวเท่านั้น (กันเมนูแม่ติด active ตอนอยู่หน้าลูก) */
  exact?: boolean
}
export interface StaffNavGroup {
  label: string
  items: StaffNavItem[]
}

/**
 * เมนู Staff/Owner — แสดงเฉพาะที่บทบาทเข้าถึงได้ (DESIGN.md §5)
 * หมายเหตุ: เป็นการนำทางเท่านั้น สิทธิ์จริงบังคับด้วย RLS และ middleware ownerOnly
 */
export function useStaffNav() {
  const { isOwner } = useAccess()
  const route = useRoute()

  // เรียงตามความถี่ที่ใช้: งานหน้าร้านทุกวัน → ตัวเลข/รายงาน → ข้อมูลร้านที่แก้นาน ๆ ครั้ง → ตั้งค่าระบบที่ตั้งครั้งเดียว
  // ลำดับงานประจำวันตรงกับแถบเมนูล่างบนมือถือ (StaffBottomNav)

  // พนักงาน (ไม่ใช่เจ้าของร้าน): เมนูเฉพาะงานหน้าร้าน
  const staffGroups: StaffNavGroup[] = [
    {
      label: 'งานประจำวัน',
      items: [
        { to: '/', label: 'หน้าหลัก', icon: House, exact: true },
        { to: '/pos', label: 'หน้าร้าน (POS)', icon: Store },
        { to: '/queue', label: 'คิว', icon: ListOrdered },
        { to: '/bookings', label: 'การจอง', icon: CalendarCheck },
        { to: '/expenses', label: 'รายจ่าย', icon: ReceiptText },
        { to: '/my-pay', label: 'รายได้ของฉัน', icon: Wallet },
      ],
    },
  ]

  const ownerGroups: StaffNavGroup[] = [
    {
      label: 'งานประจำวัน',
      items: [
        { to: '/', label: 'แดชบอร์ด', icon: LayoutDashboard, exact: true },
        { to: '/pos', label: 'หน้าร้าน (POS)', icon: Store },
        { to: '/queue', label: 'คิว', icon: ListOrdered },
        { to: '/bookings', label: 'การจอง', icon: CalendarCheck },
        { to: '/expenses', label: 'รายจ่าย', icon: ReceiptText },
        { to: '/customers', label: 'รายการ', icon: ClipboardList },
      ],
    },
    {
      label: 'รายงาน',
      items: [
        { to: '/owner', label: 'ภาพรวมทุกสาขา', icon: ChartColumn },
        { to: '/reports/finance', label: 'รายงานการเงิน', icon: FileChartColumn },
        { to: '/reports/therapists', label: 'ข้อมูลหมอ', icon: UserCheck },
        { to: '/reports/statement', label: 'Statement ร้าน', icon: FileText },
      ],
    },
    {
      label: 'จัดการร้าน',
      items: [
        { to: '/employees', label: 'พนักงาน', icon: UserCog },
        { to: '/services', label: 'บริการและราคา', icon: Sparkles },
        { to: '/branches', label: 'สาขา', icon: Building2 },
        { to: '/resources', label: 'เตียงและอุปกรณ์', icon: BedDouble },
      ],
    },
    {
      label: 'ตั้งค่า',
      items: [
        { to: '/settings', label: 'ตั้งค่าบริษัท', icon: Settings, exact: true },
        { to: '/settings/line', label: 'LINE OA', icon: MessageCircle },
        { to: '/settings/devices', label: 'PIN เจ้าของร้าน', icon: KeyRound },
      ],
    },
  ]

  const groups = computed<StaffNavGroup[]>(() => (isOwner.value ? ownerGroups : staffGroups))

  const isActive = (i: StaffNavItem) => (i.exact ? route.path === i.to : route.path === i.to || route.path.startsWith(`${i.to}/`))

  /** breadcrumb: กลุ่ม › หน้า (› รายละเอียด) */
  const crumbs = computed(() => {
    for (const g of groups.value) {
      const item = g.items.find(isActive)
      if (item) {
        const detail = route.path !== item.to
        return [{ label: g.label }, { label: item.label, to: detail ? item.to : undefined }, ...(detail ? [{ label: 'รายละเอียด' }] : [])]
      }
    }
    if (route.path.startsWith('/checkout')) return [{ label: 'งานประจำวัน' }, { label: 'คิว', to: '/queue' }, { label: 'ชำระเงิน' }]
    return [{ label: isOwner.value ? 'แดชบอร์ด' : 'หน้าหลัก' }]
  })

  return { groups, isActive, crumbs }
}
