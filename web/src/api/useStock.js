import { onMounted, ref, computed } from 'vue'
import { api, errorMessage } from './client.js'
import { emptyOverview, isLow } from '../domain.js'

export function useStock() {
  const data = ref(emptyOverview())
  const loading = ref(true), failed = ref('')
  const all = computed(()=>data.value.items)
  const enabled = computed(()=>all.value.filter(i=>i.active))
  const low = computed(()=>enabled.value.filter(isLow).sort((a,b)=>a.available-b.available))
  let last=0
  async function load() {
    const seq=++last
    loading.value=true
    failed.value=''
    try {
      const {data:incoming}=await api.get('/inventory/overview')
      if (seq===last) data.value=incoming
    } catch(e) { if (seq===last) failed.value=errorMessage(e) }
    finally { if (seq===last) loading.value=false }
  }
  onMounted(load)
  return {data,all,enabled,low,loading,failed,load}
}
