import { z } from 'zod'

export type { Database, Json, Tables } from './database.types'
export { promptPayPayload } from './promptpay'

// -----------------------------------------------------------------------------
// สิทธิ์ (ใช้แสดงผลเท่านั้น — การบังคับจริงอยู่ที่ RLS)
// -----------------------------------------------------------------------------
export type MembershipRole = 'OWNER' | 'STAFF'

export interface AccessBranch {
  branch_id: string
  code: string
  name: string
}

export interface AccessCompany {
  company_id: string
  company_code: string
  company_name: string
  role: MembershipRole
  owner_mfa_required: boolean
  branches: AccessBranch[]
}

export interface MyAccess {
  user_id: string | null
  aal: 'aal1' | 'aal2'
  companies: AccessCompany[]
}

// -----------------------------------------------------------------------------
// Validation (ตรวจซ้ำฝั่ง DB เสมอ)
// -----------------------------------------------------------------------------
export const pinSchema = z
  .string()
  .regex(/^[0-9]{6}$/, 'PIN ต้องเป็นตัวเลข 6 หลัก')

export const emailSchema = z.string().trim().toLowerCase().email('อีเมลไม่ถูกต้อง')

export const passwordSchema = z
  .string()
  .min(10, 'รหัสผ่านอย่างน้อย 10 ตัวอักษร')
  .regex(/[a-z]/, 'ต้องมีตัวพิมพ์เล็ก')
  .regex(/[A-Z]/, 'ต้องมีตัวพิมพ์ใหญ่')
  .regex(/[0-9]/, 'ต้องมีตัวเลข')

export const phoneSchema = z
  .string()
  .trim()
  .regex(/^[0-9+\-\s]{6,20}$/, 'เบอร์โทรไม่ถูกต้อง')

export const displayNameSchema = z.string().trim().min(1, 'กรุณากรอกชื่อ').max(120)

/** เบอร์โทรไทย (รับ +66 / ขีด / ช่องว่าง) — DB normalize ซ้ำเสมอ */
export function normalizeThaiPhone(input: string): string | null {
  let v = input.replace(/[^0-9]/g, '')
  if (v.startsWith('66') && (v.length === 11 || v.length === 12)) v = `0${v.slice(2)}`
  return /^0[0-9]{8,9}$/.test(v) ? v : null
}

export const thaiPhoneSchema = z
  .string()
  .refine((v) => normalizeThaiPhone(v) !== null, 'เบอร์โทรไม่ถูกต้อง (เช่น 0812345678)')
  .transform((v) => normalizeThaiPhone(v)!)

export const personNameSchema = z.string().trim().min(1, 'กรุณากรอกชื่อ').max(100)

/** 60 -> "1 ชม", 90 -> "1.5 ชม", 45 -> "45 นาที", 75 -> "1 ชม 15 นาที" */
export function formatDuration(minutes: number): string {
  if (minutes < 60) return `${minutes} นาที`
  if (minutes % 30 === 0) return `${minutes / 60} ชม`
  return `${Math.floor(minutes / 60)} ชม ${minutes % 60} นาที`
}

export interface PricingSnapshot {
  id: string
  price: number
  therapist_fee: number
  effective_from: string
}

export interface PricingOption {
  option_id: string
  duration_minutes: number
  is_active: boolean
  current: PricingSnapshot | null
  scheduled: PricingSnapshot | null
  history: Array<PricingSnapshot & { effective_to: string | null; status: 'ACTIVE' | 'CANCELLED'; reason: string }> | null
}

export interface BranchServicePricing {
  branch_service_id: string
  service_id: string
  is_active: boolean
  options: PricingOption[]
}

export function formatBaht(value: number): string {
  return new Intl.NumberFormat('th-TH', { style: 'currency', currency: 'THB', maximumFractionDigits: 0 }).format(value)
}

export interface CurrentPolicy {
  id: string
  version: string
  title: string
  content: string
  published_at: string
}

export interface MyCustomer {
  customer_id: string
  first_name: string
  last_name: string
  phone: string
  email: string | null
  created_at: string
  consents: Partial<Record<'PRIVACY_NOTICE' | 'MARKETING', { granted: boolean; recorded_at: string; version: string }>>
  pending_deletion: boolean
}

export interface CustomerDetail {
  customer_id: string
  first_name: string
  last_name: string
  phone: string | null
  email: string | null
  staff_note: string | null
  is_member: boolean
  created_channel: 'ONLINE' | 'STAFF'
  status: 'ACTIVE' | 'MERGED' | 'ANONYMIZED'
  merged_into_id: string | null
  created_at: string
  marketing_consent: boolean | null
  /** ประวัติการจอง ล่าสุดก่อน (สูงสุด 50) */
  bookings: CustomerBooking[]
}

export interface CustomerBooking {
  booking_id: string
  booking_code: string | null
  channel: 'ONLINE' | 'STAFF'
  status: BookingStatus
  starts_at: string
  ends_at: string
  items_count: number
  total_amount: number
  deposit_required: number
  deposit_status: DepositStatus
  customer_note: string | null
  created_at: string
  branch_name: string
  items: Array<{ service_name: string; duration_minutes: number; price: number }>
}

export const employeeCodeSchema = z
  .string()
  .trim()
  .regex(/^[A-Za-z0-9][A-Za-z0-9_-]{0,19}$/, 'รหัสพนักงานใช้ A-Z 0-9 - _ ไม่เกิน 20 ตัว')

export const nicknameSchema = z.string().trim().min(1, 'กรุณากรอกชื่อเล่น').max(60)

export const reasonSchema = z.string().trim().min(3, 'กรุณาระบุเหตุผลอย่างน้อย 3 ตัวอักษร').max(500)

export const employeeStatusLabels: Record<'ACTIVE' | 'INACTIVE' | 'RESIGNED', string> = {
  ACTIVE: 'ทำงาน',
  INACTIVE: 'ระงับ',
  RESIGNED: 'ลาออก',
}

export const scheduleStatusLabels: Record<'SCHEDULED' | 'LEAVE' | 'CANCELLED', string> = {
  SCHEDULED: 'เข้างาน',
  LEAVE: 'ลา',
  CANCELLED: 'ยกเลิก',
}

export const isoDowLabels = ['', 'จันทร์', 'อังคาร', 'พุธ', 'พฤหัสบดี', 'ศุกร์', 'เสาร์', 'อาทิตย์'] as const

// -----------------------------------------------------------------------------
// วันเวลา Asia/Bangkok (UTC+7 ไม่มี DST) — ใช้กับ input วันที่/เวลาในหน้าจอ
// -----------------------------------------------------------------------------
export const BANGKOK_OFFSET = '+07:00'

/** 'YYYY-MM-DD' + 'HH:mm' (เวลาไทย) -> ISO timestamptz */
export function bangkokIso(date: string, time: string): string {
  return `${date}T${time}:00${BANGKOK_OFFSET}`
}

/** บวกวันให้ 'YYYY-MM-DD' */
export function addDays(date: string, days: number): string {
  const d = new Date(`${date}T00:00:00Z`)
  d.setUTCDate(d.getUTCDate() + days)
  return d.toISOString().slice(0, 10)
}

/** วันที่ปัจจุบันตามเวลาไทย 'YYYY-MM-DD' */
export function bangkokToday(now: Date = new Date()): string {
  return new Date(now.getTime() + 7 * 3600_000).toISOString().slice(0, 10)
}

/** วันจันทร์ของสัปดาห์ที่มี date */
export function mondayOf(date: string): string {
  const dow = new Date(`${date}T00:00:00Z`).getUTCDay() // 0=อาทิตย์
  return addDays(date, dow === 0 ? -6 : 1 - dow)
}

/** timestamptz -> { date: 'YYYY-MM-DD', time: 'HH:mm' } ตามเวลาไทย */
export function toBangkokParts(iso: string): { date: string; time: string } {
  const s = new Date(new Date(iso).getTime() + 7 * 3600_000).toISOString()
  return { date: s.slice(0, 10), time: s.slice(11, 16) }
}

/** ช่วงกะจากวันที่ + เวลาเริ่ม/จบ (จบ <= เริ่ม = ข้ามเที่ยงคืน) */
export function shiftRange(date: string, start: string, end: string): { starts_at: string; ends_at: string } {
  return {
    starts_at: bangkokIso(date, start),
    ends_at: bangkokIso(end <= start ? addDays(date, 1) : date, end),
  }
}

// -----------------------------------------------------------------------------
// Error code จาก Edge Function → ข้อความภาษาไทย
// -----------------------------------------------------------------------------
export const staffLoginErrors: Record<string, string> = {
  DEVICE_INVALID: 'เครื่องนี้ยังไม่ได้ผูกกับสาขา หรือถูกยกเลิกแล้ว',
  BRANCH_INVALID: 'ไม่พบสาขานี้ หรือสาขาปิดใช้งานแล้ว',
  INVALID_CREDENTIALS: 'PIN ไม่ถูกต้อง',
  PIN_LOCKED: 'PIN ถูกล็อกชั่วคราว กรุณารอแล้วลองใหม่ หรือติดต่อเจ้าของร้าน',
  RATE_LIMITED: 'ลองหลายครั้งเกินไป กรุณารอสักครู่',
  INVALID_BODY: 'ข้อมูลไม่ถูกต้อง',
  OUTSIDE_SHOP: 'เข้าระบบได้เฉพาะในร้าน · ตำแหน่งของเครื่องนี้อยู่นอกพื้นที่ร้าน',
  LOCATION_REQUIRED: 'เข้าระบบได้เฉพาะในร้าน · กรุณาอนุญาตให้เบราว์เซอร์เข้าถึงตำแหน่ง แล้วลองใหม่',
  INTERNAL_ERROR: 'ระบบขัดข้อง กรุณาลองใหม่',
}

// -----------------------------------------------------------------------------
// การจอง (Phase 4)
// -----------------------------------------------------------------------------
export type BookingStatus = 'PENDING' | 'CONFIRMED' | 'CHECKED_IN' | 'COMPLETED' | 'CANCELLED' | 'NO_SHOW' | 'EXPIRED'
export type DepositStatus =
  | 'NOT_REQUIRED' | 'AWAITING_PAYMENT' | 'PENDING_REVIEW' | 'PAID' | 'REFUND_PENDING' | 'REFUNDED' | 'FORFEITED'

export const bookingStatusLabels: Record<BookingStatus, string> = {
  PENDING: 'รอยืนยัน',
  CONFIRMED: 'ยืนยันแล้ว',
  CHECKED_IN: 'เช็กอินแล้ว',
  COMPLETED: 'เสร็จสิ้น',
  CANCELLED: 'ยกเลิก',
  NO_SHOW: 'ไม่มาตามนัด',
  EXPIRED: 'หมดเวลา',
}

export const depositStatusLabels: Record<DepositStatus, string> = {
  NOT_REQUIRED: 'ไม่มีมัดจำ',
  AWAITING_PAYMENT: 'รอชำระมัดจำ',
  PENDING_REVIEW: 'รอตรวจสลิป',
  PAID: 'ชำระมัดจำแล้ว',
  REFUND_PENDING: 'รอคืนมัดจำ',
  REFUNDED: 'คืนมัดจำแล้ว',
  FORFEITED: 'ริบมัดจำ',
}

export interface BookingView {
  booking_id: string
  booking_code: string | null
  status: BookingStatus
  channel: 'ONLINE' | 'STAFF'
  starts_at: string
  ends_at: string
  branch: { id: string; name: string; phone: string | null; address: string | null }
  customer_name: string
  customer_note: string | null
  items: Array<{ service_name: string; service_name_en: string | null; duration_minutes: number; unit_price: number; line_total: number }>
  total_amount: number
  deposit_required: number
  deposit_status: DepositStatus
  hold_expires_at: string | null
  can_upload_slip: boolean
  payment: { promptpay_id: string; account_name: string; bank_name: string | null; amount: number } | null
  last_slip: { status: 'PENDING_REVIEW' | 'VERIFIED' | 'REJECTED'; message: string | null; created_at: string } | null
  cancel_reason: string | null
  cancelled_at: string | null
  created_at: string
  tracking_token?: string
  slip_outcome?: 'VERIFIED' | 'REJECTED' | 'REVIEW'
  slip_message?: string
  /** ผูกการจองนี้กับ LINE ของลูกค้าแล้ว (ได้ยืนยัน/เตือนนัดทาง LINE) */
  line_linked?: boolean
}

export interface AvailableSlot {
  starts_at: string
  time: string
}

/** เวลาเริ่มของหน้า POS — คืนทุกช่วง รวมช่วงที่เต็ม (full) พร้อมทรัพยากรที่ไม่พอ */
export interface PosStartSlot extends AvailableSlot {
  full: boolean
  resources: Array<{ name: string; used: number; capacity: number; need: number }>
}

export interface StaffBookingDeposit {
  deposit_id: string
  status: 'PENDING_REVIEW' | 'VERIFIED' | 'REJECTED'
  amount: number
  slip_path: string | null
  provider_code: number | null
  provider_message: string | null
  slip_amount: number | null
  slip_trans_ref: string | null
  slip_trans_at: string | null
  slip_sender_name: string | null
  slip_receiver_name: string | null
  refund_status: 'NONE' | 'PENDING' | 'REFUNDED' | 'FORFEITED'
  refund_reference: string | null
  created_at: string
}

export interface StaffBookingRow {
  booking_id: string
  booking_code: string | null
  status: BookingStatus
  channel: 'ONLINE' | 'STAFF'
  starts_at: string
  ends_at: string
  customer_id: string
  customer_name: string
  phone_masked: string | null
  is_member: boolean
  items: Array<{ service_name: string; duration_minutes: number; unit_price: number }>
  total_amount: number
  deposit_required: number
  deposit_status: DepositStatus
  hold_expires_at: string | null
  customer_note: string | null
  staff_note: string | null
  cancel_reason: string | null
  deposits: StaffBookingDeposit[] | null
}

export function bangkokTime(iso: string): string {
  return new Date(iso).toLocaleTimeString('th-TH', { hour: '2-digit', minute: '2-digit', timeZone: 'Asia/Bangkok' })
}

export function bangkokDateLong(iso: string): string {
  return new Date(iso).toLocaleDateString('th-TH', { dateStyle: 'full', timeZone: 'Asia/Bangkok' })
}

/** UUID สำหรับ Idempotency-Key */
export function newIdempotencyKey(): string {
  return crypto.randomUUID()
}

// -----------------------------------------------------------------------------
// Phase 5: POS & คิว
// -----------------------------------------------------------------------------
export type QueueStatus = 'WAITING' | 'CALLED' | 'ACCEPTED' | 'IN_SERVICE' | 'COMPLETED' | 'CANCELLED'
export type OrderStatus = 'OPEN' | 'COMPLETED' | 'CANCELLED'
export type OrderChannel = 'ONLINE' | 'WALK_IN' | 'STAFF'

export const queueStatusLabels: Record<QueueStatus, string> = {
  WAITING: 'รอเรียก',
  CALLED: 'เรียกแล้ว รอหมอรับ',
  ACCEPTED: 'หมอรับแล้ว',
  IN_SERVICE: 'กำลังให้บริการ',
  COMPLETED: 'เสร็จแล้ว',
  CANCELLED: 'ยกเลิก',
}

export const orderChannelLabels: Record<OrderChannel, string> = {
  ONLINE: 'จองออนไลน์',
  WALK_IN: 'Walk-in',
  STAFF: 'จองผ่านร้าน',
}

/** เลขคิวแสดงผล 3 หลัก เช่น 007 */
export function formatQueueNumber(n: number): string {
  return String(n).padStart(3, '0')
}

export interface PosOrderItem {
  item_id: string
  service_name: string
  duration_minutes: number
  unit_price: number
  item_status: 'ACTIVE' | 'CANCELLED'
  queue_id: string
  queue_number: number
  queue_status: QueueStatus
  follows_queue_id: string | null
  planned_starts_at: string
  planned_ends_at: string
  called_at: string | null
  started_at: string | null
  completed_at: string | null
  cancel_reason: string | null
  therapist: {
    /** null = หมอวิ่ง (กรอกชื่อ) */
    employee_id: string | null
    nickname: string
    user_id: string | null
    is_freelance?: boolean
    /** ค่าน้ำมันหมอวิ่ง (บาท) ที่บันทึกเป็นรายจ่าย */
    fuel_amount?: number | null
    assignment_status: 'ASSIGNED' | 'ACCEPTED' | 'IN_SERVICE' | 'COMPLETED'
    off_shift_confirmed: boolean
    started_at: string | null
  } | null
  handovers: Array<{ nickname: string; started_at: string; ended_at: string; reason: string }>
}

export interface PosOrder {
  order_id: string
  channel: OrderChannel
  status: OrderStatus
  business_date: string
  booking_id: string | null
  booking_code: string | null
  customer_id: string | null
  customer_name: string | null
  phone_masked: string | null
  note: string | null
  cancel_reason: string | null
  created_at: string
  items: PosOrderItem[]
}

export interface PosTherapist {
  employee_id: string
  nickname: string
  user_id: string
  photo_path: string | null
  on_shift: boolean
  busy_queue_number: number | null
  busy_status: 'ASSIGNED' | 'ACCEPTED' | 'IN_SERVICE' | null
}

export interface PosBoard {
  business_date: string
  is_today: boolean
  session: {
    session_id: string
    opened_at: string
    opening_cash: number
    opened_by_name: string | null
    business_date: string
  } | null
  orders: PosOrder[]
  therapists: PosTherapist[]
}

// -----------------------------------------------------------------------------
// Phase 6: Service Management
// -----------------------------------------------------------------------------
/** ย้อนเริ่ม/จบบริการได้ภายในเวลานี้ (ตรงกับ DB) */
export const QUEUE_UNDO_MINUTES = 15
/** เตือนบนกระดานเมื่อเลยเวลาจบเกินนี้ */
export const QUEUE_OVERDUE_MINUTES = 10

export interface ServiceHistoryRow {
  business_date: string
  branch_name: string
  service_name: string
  service_name_en: string | null
  duration_minutes: number
  unit_price: number
  line_total: number
  started_at: string
  completed_at: string
  therapists: string[]
}

export interface WorkHistoryRow {
  assignment_id: string
  business_date: string
  branch_name: string
  queue_number: number
  service_name: string
  duration_minutes: number
  started_at: string
  ended_at: string
  worked_minutes: number
  handover: boolean
  off_shift: boolean
  fee_estimate: number | null
}

export interface WorkHistory {
  rows: WorkHistoryRow[]
  total_count: number
  total_minutes: number
  total_fee_estimate: number
}

export interface TherapistSummaryRow {
  /** null = หมอวิ่ง (ไม่มีบัญชีพนักงาน) */
  employee_id: string | null
  employee_code: string | null
  nickname: string
  /** REGULAR = หมอประจำ · WALK_IN = หมอวิ่ง (migration 075) */
  kind?: 'REGULAR' | 'WALK_IN'
  services: number
  worked_minutes: number
  off_shift_count: number
  handover_count: number
  /** ค่าแรงจากงาน (commissions SERVICE) */
  fee_estimate: number
  /** เงินเติมประกันมือ (commissions GUARANTEE) */
  guarantee: number
  /** รายการปรับ (+/−) */
  adjustments: number
  tips: number
  /** ทิปแยกตามวิธีจ่าย (migration 096) · tips = tips_cash + tips_transfer */
  tips_cash?: number
  tips_transfer?: number
  /** ค่าแรงรวม = ค่าแรง + ประกันมือ + ปรับ + ทิป */
  pay_total: number
}

/** ข้อความแยกทิปตามวิธีจ่าย เช่น "โอน ฿40 · เงินสด ฿100" (ว่างถ้าไม่มีข้อมูลแยก) */
export function tipMethodText(r: { tips_cash?: number | string; tips_transfer?: number | string }): string {
  const cash = Number(r.tips_cash) || 0
  const transfer = Number(r.tips_transfer) || 0
  const parts: string[] = []
  if (transfer > 0) parts.push(`โอน ${formatBaht(transfer)}`)
  if (cash > 0) parts.push(`เงินสด ${formatBaht(cash)}`)
  return parts.join(' · ')
}

/** ค่าแรงรายวันของหมอหนึ่งคน (therapist_pay_daily) */
export interface TherapistPayDay {
  date: string
  services: number
  fee: number
  guarantee: number
  /** ยอดประกันมือของวันนั้น (เช่น 400) · null = ไม่ได้ประกัน */
  guarantee_base: number | null
  adjustments: number
  tips: number
  total: number
  jobs: Array<{ time: string | null; service_name: string; minutes: number; fee: number; handover: boolean; method?: string | null }>
}

export interface StaffDashboard {
  business_date: string
  queue: { waiting: number; called: number; in_service: number; completed: number; overdue: number }
  bookings: { total: number; awaiting_check_in: number; checked_in: number; slip_review: number }
  walk_in_orders: number
  resources: Array<{ resource_type_id: string; name: string; status: string; total: number; in_use: number }>
  session: { session_id: string; opened_at: string; opening_cash: number } | null
  my_queue: Array<{ queue_id: string; queue_number: number; status: QueueStatus; service_name: string; duration_minutes: number }>
}

// -----------------------------------------------------------------------------
// Phase 7: การเงินหน้าร้าน
// -----------------------------------------------------------------------------
export type InvoiceStatus = 'DRAFT' | 'ISSUED' | 'PARTIALLY_PAID' | 'PAID' | 'VOID'
export type PaymentMethod = 'CASH' | 'BANK_TRANSFER' | 'QR' | 'DEPOSIT'

export const invoiceStatusLabels: Record<InvoiceStatus, string> = {
  DRAFT: 'ร่าง',
  ISSUED: 'รอชำระ',
  PARTIALLY_PAID: 'จ่ายบางส่วน',
  PAID: 'จ่ายครบ',
  VOID: 'ยกเลิกบิลแล้ว',
}

export const paymentMethodLabels: Record<PaymentMethod, string> = {
  CASH: 'เงินสด',
  BANK_TRANSFER: 'โอน',
  QR: 'QR',
  DEPOSIT: 'มัดจำ',
}

export interface InvoiceView {
  invoice_id: string
  service_order_id: string
  invoice_number: string | null
  receipt_number: string | null
  status: InvoiceStatus
  business_date: string
  customer_name: string | null
  subtotal: number
  discount_total: number
  total: number
  paid_amount: number
  refunded_amount: number
  balance: number
  issued_at: string | null
  paid_at: string | null
  void_reason: string | null
  max_staff_discount_percent: number
  items: Array<{
    invoice_item_id: string
    description: string
    duration_minutes: number
    unit_price: number
    discount_amount: number
    discount_reason: string | null
    line_total: number
  }>
  payments: Array<{
    payment_id: string
    method: PaymentMethod
    amount: number
    status: 'SUCCESS' | 'VOID'
    verification: 'AUTO' | 'MANUAL' | null
    slip_path: string | null
    slip_trans_ref: string | null
    manual_reason: string | null
    received_at: string
    received_by_name: string | null
    refunded: number
    void_reason: string | null
  }>
  tips: Array<{ tip_id: string; nickname: string; method: string; amount: number; status: string }>
  deposit_available: number | null
}

export interface SlipCheck {
  slip_check_id: string
  outcome: 'VERIFIED' | 'REJECTED' | 'REVIEW'
  message: string | null
  slip_amount: number | null
  slip_path: string
}

export interface FinanceBoard {
  business_date: string
  session_id: string | null
  invoices: Array<{
    invoice_id: string
    service_order_id: string
    invoice_number: string | null
    status: InvoiceStatus
    business_date: string
    total: number
    paid_amount: number
    balance: number
    customer_name: string | null
  }>
  outstanding: number
  today_sales: number
  unpaid_cash_tips: Array<{ employee_id: string | null; freelance_name: string | null; nickname: string; amount: number }>
}

export interface SessionRow {
  session_id: string
  status: 'OPEN' | 'CLOSED'
  business_date: string
  opened_at: string
  opened_by_name: string | null
  opening_cash: number
  closed_at: string | null
  closed_by_name: string | null
  actual_cash: number | null
  cash_difference: number | null
  close_note: string | null
  review_status: 'PENDING' | 'APPROVED' | 'REJECTED' | null
  review_note: string | null
  cash_sales?: number
  transfer_sales?: number
  qr_sales?: number
  cash_tips?: number
  cash_in?: number
  cash_out?: number
  cash_refunds?: number
  expected_cash?: number
}

export interface ExpenseRow {
  expense_id: string
  amount: number
  note: string
  /** null = ค่าน้ำมันหมอวิ่ง (ระบบบันทึกเอง ไม่มีรูป) */
  photo_path: string | null
  category?: 'GENERAL' | 'FREELANCE_FUEL'
  /** เจ้าของร้านเป็นผู้จ่าย — พนักงานมองไม่เห็น (migration 106) */
  by_owner?: boolean
  occurred_on: string
  payment_source: 'CASH_DRAWER' | 'OTHER'
  is_large: boolean
  status: 'RECORDED' | 'VOID'
  recorded_by_name: string | null
  created_at: string
  session_open: boolean | null
  void_requested_at: string | null
  void_request_reason: string | null
  void_reason: string | null
}

// -----------------------------------------------------------------------------
// Phase 8: การเงินส่วนกลาง
// -----------------------------------------------------------------------------
/** เลิกใช้ FREELANCE แล้ว (migration 064) — หมอที่มีบัญชีเป็นหมอประจำทุกคน */
export type EmploymentType = 'REGULAR'
export const employmentTypeLabels: Record<EmploymentType, string> = { REGULAR: 'หมอประจำ' }

export interface AttendanceToday {
  employee_id: string
  user_id: string
  nickname: string
  employment_type: EmploymentType
  clock_in_at: string | null
  clock_out_at: string | null
}

export interface AttendanceRow {
  employee_id: string
  nickname: string
  employment_type: EmploymentType
  branch_id: string
  business_date: string
  shift_start: string | null
  shift_end: string | null
  clock_in_at: string | null
  clock_out_at: string | null
  rate: number
  earned: number
  has_shift: boolean
  attended: boolean
  override_grant: boolean | null
  override_reason: string | null
  qualified: boolean
  topup: number
}

export interface PayoutView {
  payout_id: string
  period_to: string
  status: 'DRAFT' | 'PAID' | 'CANCELLED'
  total: number
  method: 'BANK_TRANSFER' | 'CASH' | null
  reference: string | null
  note: string | null
  paid_at: string | null
  created_at: string
  items: Array<{
    employee_id: string
    nickname: string
    employee_code: string
    service_total: number
    guarantee_total: number
    adjustment_total: number
    tip_total: number
    net_amount: number
  }>
}

export interface CommissionSummary {
  employees: Array<{
    employee_id: string
    nickname: string
    employee_code: string
    employment_type: EmploymentType
    service: number
    guarantee: number
    adjustments: number
    unpaid: number
    paid: number
    unpaid_tips: number
  }>
  adjustments: Array<{
    adjustment_id: string
    nickname: string
    business_date: string
    amount: number
    source: 'MANUAL' | 'VOID_REVERSAL' | 'GUARANTEE_RECALC'
    reason: string
    status: 'OPEN' | 'PAID'
  }>
  payouts: PayoutView[]
}

export const adjustmentSourceLabels = {
  MANUAL: 'ปรับเอง',
  VOID_REVERSAL: 'กลับรายการ (Void/คืนเงิน)',
  GUARANTEE_RECALC: 'ปรับประกันมือ',
} as const

export interface DailyClosingFigures {
  cash_sales: number
  transfer_sales: number
  qr_sales: number
  deposit_applied: number
  refunds: number
  forfeited_deposits: number
  expenses: number
  net_revenue: number
  sessions: number
  open_sessions: number
  cash_difference: number
  rejected_sessions: number
  tips: number
  outstanding: number
  service_commission: number
  guarantee_topups: Array<{ employee_id: string; nickname: string; rate: number; earned: number; qualified: boolean; topup: number }>
}

export interface DailyClosingRow {
  closing_id: string
  branch_id: string
  branch_name: string
  business_date: string
  status: 'SUBMITTED' | 'APPROVED' | 'REJECTED'
  figures: DailyClosingFigures
  submit_note: string | null
  submitted_by_name: string | null
  submitted_at: string
  review_note: string | null
  reviewed_at: string | null
  adjustment_amount: number
  adjustment_note: string | null
}

export interface FinancialPeriodRow {
  period_start: string
  status: 'LOCKED' | 'OPEN'
  locked_at: string | null
  reopened_at: string | null
  reopen_reason: string | null
  pending_closings: number
}

export interface FinanceReportRow {
  period: string
  branch_id: string
  branch_name: string
  cash_sales: number
  transfer_sales: number
  qr_sales: number
  deposit_applied: number
  refunds: number
  forfeited_deposits: number
  net_revenue: number
  expenses: number
  commission_cost: number
  gross_profit: number
}

export interface FinanceReport {
  rows: FinanceReportRow[]
  hq_expenses: number
  hq_commission_adjustments: number
  daily_adjustments: number
  outstanding: number
}

export interface OwnerDashboard {
  today: string
  kpis: {
    today: { revenue: number; expenses: number; profit: number }
    yesterday: { revenue: number }
    month: { revenue: number; expenses: number; commission: number; profit: number }
    prev_month_same_period: { revenue: number }
    year: { revenue: number; profit: number }
    prev_year_same_period: { revenue: number }
  }
  hq_expenses_month: number
  daily: Array<{ date: string; revenue: number; profit: number }>
  monthly: Array<{ month: string; revenue: number; profit: number }>
  branches: Array<{
    branch_id: string
    branch_name: string
    revenue: number
    expenses: number
    commission: number
    profit: number
    outstanding: number
    customers: number
    orders: number
    walk_ins: number
    bookings: number
  }>
  actions: {
    sessions_pending: number
    closings_pending: number
    expense_void_requests: number
    large_expenses_month: number
    unpaid_commission: number
    deposits_to_refund: number
  }
}

export interface AbnormalExpenseRow {
  expense_id: string
  branch_name: string
  occurred_on: string
  amount: number
  note: string
  status: 'RECORDED' | 'VOID'
  recorded_by_name: string | null
  created_at: string
  flags: Array<'LARGE' | 'FREQUENT_VOID' | 'OUTSIDE_HOURS' | 'DUPLICATE'>
}

export const abnormalFlagLabels = {
  LARGE: 'ยอดสูง',
  FREQUENT_VOID: 'ยกเลิกบ่อย',
  OUTSIDE_HOURS: 'นอกเวลาทำการ',
  DUPLICATE: 'ยอดซ้ำวันเดียวกัน',
} as const

export interface MyEarnings {
  employment_type: EmploymentType
  days: Array<{ business_date: string; clock_in_at: string | null; clock_out_at: string | null; service: number | null; guarantee: number | null }>
  unpaid: number
  unpaid_tips: number
  payouts: Array<{ paid_at: string; period_to: string; method: string; net_amount: number }>
}

/** แปลงแถวเป็น CSV (มี BOM ให้ Excel อ่านภาษาไทยถูก) */
export function toCsv(headers: Array<[key: string, label: string]>, rows: Array<Record<string, unknown>>): string {
  const esc = (v: unknown) => {
    const t = v === null || v === undefined ? '' : String(v)
    return /[",\n]/.test(t) ? '"' + t.replace(/"/g, '""') + '"' : t
  }
  const lines = [headers.map(([, l]) => esc(l)).join(',')]
  for (const r of rows) lines.push(headers.map(([k]) => esc(r[k])).join(','))
  return '\uFEFF' + lines.join('\r\n')
}

// -----------------------------------------------------------------------------
// รูปสาธารณะ (รูปบริการ/รูปสาขา): Cloudinary หรือ Supabase Storage เดิม
//   ค่าในคอลัมน์ image_path:
//     "cloudinary:<public_id>"  → Cloudinary (f_auto,q_auto + ย่อตามความกว้าง)
//     อื่น ๆ                    → path ใน bucket ของ Supabase Storage (รูปก่อนย้าย)
// -----------------------------------------------------------------------------
export const CLOUDINARY_PREFIX = 'cloudinary:'

export function publicImageUrl(
  path: string | null | undefined,
  opts: { supabaseUrl: string; bucket: string; cloudName?: string | null; width?: number },
): string | null {
  if (!path) return null
  if (path.startsWith(CLOUDINARY_PREFIX)) {
    if (!opts.cloudName) return null
    const id = path.slice(CLOUDINARY_PREFIX.length)
    const t = ['f_auto', 'q_auto', ...(opts.width ? ['c_limit', `w_${opts.width}`] : [])].join(',')
    return `https://res.cloudinary.com/${opts.cloudName}/image/upload/${t}/${id}`
  }
  return `${opts.supabaseUrl.replace(/\/$/, '')}/storage/v1/object/public/${opts.bucket}/${path}`
}
