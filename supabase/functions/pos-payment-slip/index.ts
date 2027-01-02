// POST /functions/v1/pos-payment-slip   (multipart/form-data, ต้องมี JWT ของพนักงาน)
// fields: file (รูปสลิปที่พนักงานถ่าย ส่งซ้ำได้หลายไฟล์), invoice_id, amount (ยอดที่ลูกค้าโอน)
//         previous_slip_check_id (ไม่บังคับ) = แนบเพิ่มต่อจากสลิปที่แนบไว้แล้ว — รวมสูงสุด 5 รูป
// ขั้นตอน: ตรวจสิทธิ์สาขา (pos_invoice_slip_context) → เก็บสลิปบน Cloudinary (private/authenticated)
//          → record_payment_slip_check (แนบสลิปเป็นหลักฐาน — ไม่ตรวจสลิปอัตโนมัติ) → คืน slip_check_id
// (เดิมเก็บที่ bucket payment-slips + ตรวจด้วย SlipOK — สลิปเก่ายังเปิดดูได้ผ่าน payment-slip-url)
import { adminClient, clientIp, dbErrorResponse, json, preflight, rateLimit, userClient, UUID_RE } from '../_shared/http.ts'
import { CLOUDINARY_PREFIX, cloudinaryEnv, uploadPrivate } from '../_shared/cloudinary.ts'

const TYPES = new Set(['image/jpeg', 'image/png', 'image/webp'])
const MAX_BYTES = 5 * 1024 * 1024
const MAX_SLIPS = 5

interface SlipContext {
  invoice_id: string
  company_id: string
  branch_id: string
  balance: number
  user_id: string
}

Deno.serve(async (req) => {
  const early = preflight(req)
  if (early) return early
  if (!req.headers.get('authorization')) return json(req, 401, { error_code: 'UNAUTHORIZED' })

  let form: FormData
  try {
    form = await req.formData()
  } catch {
    return json(req, 400, { error_code: 'INVALID_BODY' })
  }
  const files = form.getAll('file')
  const previousId = String(form.get('previous_slip_check_id') ?? '')
  const invoiceId = String(form.get('invoice_id') ?? '')
  const amount = Number(form.get('amount'))
  const valid = (f: FormDataEntryValue): f is File => f instanceof File && TYPES.has(f.type) && f.size > 0 && f.size <= MAX_BYTES
  if (!files.length || files.length > MAX_SLIPS || !files.every(valid)) {
    return json(req, 400, { error_code: 'INVALID_FILE', message: 'รองรับ JPG/PNG/WebP ไม่เกิน 5 MB' })
  }
  if (!UUID_RE.test(invoiceId) || (previousId && !UUID_RE.test(previousId)) || !Number.isFinite(amount) || amount <= 0 || amount > 10_000_000) {
    return json(req, 400, { error_code: 'INVALID_BODY' })
  }

  const env = cloudinaryEnv()
  if (!env) {
    console.error('pos-payment-slip: missing CLOUDINARY_* secrets')
    return json(req, 500, { error_code: 'INTERNAL_ERROR', message: 'ยังไม่ได้ตั้งค่า Cloudinary' })
  }

  const admin = adminClient()
  try {
    if (!(await rateLimit(admin, `posslip:ip:${clientIp(req)}`, 60, 600))) {
      return json(req, 429, { error_code: 'RATE_LIMITED' })
    }

    // 1) สิทธิ์ของพนักงานต่อ Invoice นี้ (ตรวจด้วย JWT ของผู้เรียก)
    const { data, error } = await userClient(req).rpc('pos_invoice_slip_context', { p_invoice_id: invoiceId })
    if (error) return dbErrorResponse(req, error)
    const ctx = data as SlipContext | null
    if (!ctx?.invoice_id || !ctx.user_id) return json(req, 404, { error_code: 'NOT_FOUND' })

    // 2) รูปที่แนบไว้ก่อนหน้าของ Invoice เดียวกัน (กรณีแนบเพิ่มทีละใบ)
    const paths: string[] = []
    if (previousId) {
      const { data: prev, error: prevErr } = await admin
        .from('payment_slip_checks')
        .select('slip_path, extra_slip_paths')
        .eq('id', previousId)
        .eq('invoice_id', ctx.invoice_id)
        .maybeSingle()
      if (prevErr) return dbErrorResponse(req, prevErr)
      if (!prev) return json(req, 404, { error_code: 'NOT_FOUND' })
      const p = prev as { slip_path: string; extra_slip_paths: string[] }
      paths.push(p.slip_path, ...p.extra_slip_paths)
    }
    if (paths.length + files.length > MAX_SLIPS) {
      return json(req, 400, { error_code: 'INVALID_FILE', message: `แนบสลิปได้สูงสุด ${MAX_SLIPS} รูป` })
    }

    // 3) เก็บสลิปบน Cloudinary (authenticated — เปิดได้เฉพาะ URL ที่เซ็นแล้ว)
    for (const file of files) {
      const publicId = await uploadPrivate(
        env,
        file,
        `ifeew/${ctx.company_id}/${ctx.branch_id}/payment-slips/${ctx.invoice_id}`,
        crypto.randomUUID(),
      )
      paths.push(`${CLOUDINARY_PREFIX}${publicId}`)
    }

    // 4) บันทึกการแนบสลิป (service role) — ไม่ตรวจสลิป: outcome = REVIEW, ยืนยันโดยพนักงานตอนบันทึกรับเงิน
    const requested = Math.round(amount * 100) / 100
    const { data: check, error: recErr } = paths.length > 1
      ? await admin.rpc('record_payment_slip_checks', {
        p_user_id: ctx.user_id,
        p_invoice_id: ctx.invoice_id,
        p_slip_paths: paths,
        p_requested_amount: requested,
      })
      : await admin.rpc('record_payment_slip_check', {
        p_user_id: ctx.user_id,
        p_invoice_id: ctx.invoice_id,
        p_slip_path: paths[0],
        p_requested_amount: requested,
        p_outcome: 'REVIEW',
        p_provider_code: null,
        p_provider_message: null,
        p_slip: {},
      })
    if (recErr) return dbErrorResponse(req, recErr)
    return json(req, 200, check)
  } catch (e) {
    console.error('pos-payment-slip', e)
    return json(req, 500, { error_code: 'INTERNAL_ERROR' })
  }
})
