<script setup lang="ts">
// หน้าต่างรายละเอียดของหมอคนเดียวในวันที่เลือก (เปิดจากการ์ดค่าแรงบนแดชบอร์ด)
import { bangkokDateLong, bangkokIso } from '@ifeew/shared'

const props = defineProps<{ companyId: string; branchId: string | null; date: string; personKey: string; name: string }>()
const open = defineModel<boolean>('open', { required: true })
const supabase = useSupabaseClient()
const { branches } = useAccess()

const jobs = ref<DoneJob[] | null>(null)
const error = ref<string | null>(null)

let seq = 0
async function load() {
  const s = ++seq
  jobs.value = null
  error.value = null
  if (!open.value) return
  try {
    const targets = branches.value.filter((b) => !props.branchId || b.branch_id === props.branchId)
    const list = await fetchDoneJobs(supabase, targets, props.date, props.date)
    if (s === seq) jobs.value = list
  } catch (e) {
    if (s === seq) error.value = errorText(e, 'โหลดรายละเอียดไม่สำเร็จ')
  }
}
watch(() => [open.value, props.personKey, props.date, props.branchId], load, { immediate: true })
</script>

<template>
  <Dialog v-model:open="open">
    <DialogContent class="max-h-[90dvh] grid-rows-[auto_minmax(0,1fr)] sm:max-w-lg">
      <DialogHeader>
        <DialogTitle>{{ name }}</DialogTitle>
        <DialogDescription>{{ bangkokDateLong(bangkokIso(date, '12:00')) }}</DialogDescription>
      </DialogHeader>
      <div class="-mx-6 overflow-y-auto px-6">
        <Alert v-if="error" variant="destructive"><AlertDescription>{{ error }}</AlertDescription></Alert>
        <LoadingBar v-else-if="!jobs" />
        <FinanceTherapists
          v-else
          :company-id="companyId"
          :branch-id="branchId"
          :from="date"
          :to="date"
          :jobs="jobs"
          :only="personKey"
        />
      </div>
    </DialogContent>
  </Dialog>
</template>
