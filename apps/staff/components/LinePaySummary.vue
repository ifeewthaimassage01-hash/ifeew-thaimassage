<script setup lang="ts">
// ส่งค่าแรงหมอของวันเข้ากลุ่ม LINE พนักงาน แยกหมอประจำ / หมอวิ่ง (migration 101)
//   เปิด/ปิด + เวลาส่ง (ก่อนเที่ยงวัน = ของเมื่อวาน · ตั้งแต่เที่ยง = ของวันนี้) + ส่งของวันนี้ทันที
import { toast } from 'vue-sonner'

const props = defineProps<{ companyId: string }>()
const supabase = useSupabaseClient()
const { confirm } = useDialog()

interface PaySetting { enabled: boolean; time: string; last_date: string | null; groups: number }
const state = ref<PaySetting | null>(null)
const failed = ref(false)
const form = reactive({ enabled: false, time: '23:30' })
const busy = ref<'save' | 'send' | null>(null)

async function load() {
  const { data, error } = await supabase.rpc('line_pay_get', { p_company_id: props.companyId })
  failed.value = !!error
  if (error) return
  state.value = data as unknown as PaySetting
  Object.assign(form, { enabled: state.value.enabled, time: state.value.time })
}
watch(() => props.companyId, load, { immediate: true })

async function save() {
  busy.value = 'save'
  const { error } = await supabase.rpc('line_pay_save', { p_company_id: props.companyId, p_enabled: form.enabled, p_time: form.time })
  busy.value = null
  if (error) {
    toast.error(error.message || 'บันทึกไม่สำเร็จ')
    return
  }
  toast.success(form.enabled ? `จะส่งค่าแรงหมอเข้ากลุ่มทุกวัน เวลา ${form.time} น.` : 'ปิดการส่งค่าแรงหมอแล้ว')
  await load()
}

async function sendNow() {
  const ok = await confirm({
    title: 'ส่งค่าแรงหมอของวันนี้เข้ากลุ่ม?',
    description: 'ทุกคนในกลุ่ม LINE จะเห็นค่าแรงของหมอทุกคน',
    confirmText: 'ส่งเลย',
  })
  if (!ok) return
  busy.value = 'send'
  const { error } = await supabase.rpc('line_pay_send_now', { p_company_id: props.companyId })
  busy.value = null
  if (error) toast.error(error.message || 'ส่งไม่สำเร็จ')
  else toast.success('ส่งค่าแรงหมอเข้ากลุ่มแล้ว')
}

// ตัวอย่างการ์ด (ข้อมูลสมมติ) — หน้าตาตาม payBubble ใน supabase/functions/_shared/lineFlex.ts
const sample = [
  { title: 'หมอประจำ', total: '฿1,575', people: [
    { name: 'หมอ ก', total: '฿1,235', parts: [['งาน', '4'], ['ค่าแรง', '฿1,035'], ['ทิป', '฿200']] },
    { name: 'หมอ ข', total: '฿340', parts: [['งาน', '1'], ['ค่าแรง', '฿240'], ['ประกันมือ', '฿100']] },
  ] },
  { title: 'หมอวิ่ง', total: '฿330', people: [{ name: 'หมอ ค', total: '฿330', parts: [['งาน', '1'], ['ค่าแรง', '฿300'], ['ค่าน้ำมัน', '฿30']] }] },
]

const covers = computed(() => (form.time < '12:00' ? 'ของเมื่อวาน' : 'ของวันนี้'))
const dirty = computed(() => !!state.value && (form.enabled !== state.value.enabled || form.time !== state.value.time))
</script>

<template>
  <section aria-labelledby="s-pay" class="grid gap-4">
    <h2 id="s-pay" class="m-0 text-xl font-semibold text-heading">ค่าแรงหมอเข้ากลุ่ม LINE</h2>
    <div class="grid items-start gap-6 lg:grid-cols-[minmax(0,1fr)_340px]">
    <div class="grid gap-4 rounded-[18px] border border-border bg-card p-4 sm:p-5">
      <p v-if="failed" class="m-0 text-[15px] text-muted-foreground">ยังใช้ไม่ได้ ต้องอัปเดตฐานข้อมูลก่อน</p>
      <Skeleton v-else-if="!state" class="h-24 rounded-xl" />
      <p v-else-if="!state.groups" class="m-0 text-[15px] text-muted-foreground">เชื่อมกลุ่ม LINE พนักงานก่อน แล้วจึงตั้งค่าส่วนนี้ได้</p>
      <form v-else class="grid gap-4" @submit.prevent="save">
        <SwitchField v-model="form.enabled" label="ส่งค่าแรงหมอทุกวัน" hint="แยกหมอประจำและหมอวิ่ง · ทุกคนในกลุ่มจะเห็น" />
        <div class="grid gap-1.5 sm:max-w-xs">
          <TimeField v-model="form.time" label="เวลาส่ง" :disabled="!form.enabled" />
          <p class="m-0 text-sm text-muted-foreground">ส่งเวลานี้ = ค่าแรง{{ covers }}</p>
        </div>
        <div class="flex flex-wrap gap-2">
          <Button type="submit" :disabled="!dirty || busy === 'save'">{{ busy === 'save' ? 'กำลังบันทึก…' : 'บันทึก' }}</Button>
          <Button type="button" variant="outline" :disabled="busy === 'send'" @click="sendNow">{{ busy === 'send' ? 'กำลังส่ง…' : 'ส่งของวันนี้ตอนนี้' }}</Button>
        </div>
      </form>
    </div>

    <aside class="grid content-start gap-2 rounded-[18px] bg-secondary p-3 sm:p-4" aria-label="ตัวอย่างการ์ดค่าแรงหมอ">
      <span class="justify-self-center rounded-full bg-card/70 px-3 py-0.5 text-xs text-muted-foreground">ตัวอย่าง · ข้อมูลสมมติ</span>
      <div class="overflow-hidden rounded-2xl bg-card shadow-soft">
        <div class="bg-primary px-4 py-3 text-primary-foreground">
          <p class="m-0 text-base leading-snug font-bold">ค่าแรงวันอาทิตย์ที่ 20 ธันวาคม</p>
          <p class="m-0 text-xs opacity-90">ชื่อสาขา</p>
        </div>
        <div class="grid gap-1.5 px-4 py-3 text-sm">
          <span class="text-muted-foreground">รวมจ่ายหมอ</span>
          <span class="num text-2xl leading-tight font-bold text-heading">฿1,905</span>
          <div v-for="g in sample" :key="g.title" class="mt-1 grid gap-1.5 border-t border-border pt-2.5">
            <div class="flex justify-between gap-3 font-bold text-heading"><span>{{ g.title }}</span><span class="num">{{ g.total }}</span></div>
            <div v-for="m in g.people" :key="m.name" class="mt-1 grid gap-0.5">
              <div class="flex justify-between gap-3 font-semibold text-heading"><span>{{ m.name }}</span><span class="num">{{ m.total }}</span></div>
              <div v-for="[label, value] in m.parts" :key="label" class="flex justify-between gap-3 pl-3 text-xs text-muted-foreground">
                <span>{{ label }}</span><span class="num">{{ value }}</span>
              </div>
            </div>
          </div>
        </div>
      </div>
    </aside>
    </div>
  </section>
</template>
