import {computed,nextTick,onBeforeUnmount,ref,shallowRef,watch} from 'vue'
import {api,report} from './client.js'

// Page and summary are from the same statement. Invalidate stale responses
// immediately (including during debounce), and never export only the visible page.
export function useRosterPage(base,filters,enabled=true){
  const size=30,page=ref(1),loading=ref(false),failed=ref(false),saving=ref(false)
  const result=shallowRef(null),anchor=ref(null)
  const summary=computed(()=>result.value?.summary||{})
  const rows=computed(()=>result.value?.rows||[])
  const total=computed(()=>result.value?.total||0)
  const departments=computed(()=>[...(result.value?.departments||[])].sort((a,b)=>a.localeCompare(b,'zh-CN')))
  let timer,sequence=0,controller,disposed=false
  function invalidate(){
    sequence++
    clearTimeout(timer)
    controller?.abort()
  }
  function load(delay=0){
    if(!enabled||disposed) return
    invalidate()
    const request=sequence,body={...filters.value,page:page.value,size}
    loading.value=true
    failed.value=false
    async function fetchPage(){
      controller=new AbortController()
      try{
        const {data}=await api.post(base+'/roster-page',body,{signal:controller.signal})
        if(request!==sequence) return
        result.value=data
        page.value=data.page
      }catch(e){
        if(request!==sequence) return
        failed.value=true
        result.value=null
        report(e)
      }finally{if(request===sequence) loading.value=false}
    }
    if(delay) timer=setTimeout(fetchPage,delay)
    else return fetchPage()
  }
  async function go(n){
    if(!enabled||n===page.value||loading.value||!Number.isInteger(n)) return
    page.value=n
    await load()
    await nextTick()
    if(!disposed && !loading.value && anchor.value?.getBoundingClientRect().top<70)
      anchor.value.scrollIntoView({block:'start'})
  }
  async function exportRows(write){
    if(saving.value||loading.value||!total.value) return
    saving.value=true
    const request=sequence
    try{
      const {data}=await api.post(base+'/roster-export',filters.value)
      if(request!==sequence) return
      if(data.rows.length!==data.total) throw new Error('导出不完整，请重新核对')
      await write(data.rows)
    }catch(e){if(request===sequence) report(e)}finally{saving.value=false}
  }
  if(enabled) watch(filters,(next,prev)=>{
    page.value=1
    if(prev?.view!==next.view) result.value=null
    load(prev && next.keyword && prev.keyword!==next.keyword?280:0)
  },{immediate:true})
  onBeforeUnmount(()=>{disposed=true;invalidate()})
  return {size,page,go,anchor,load,loading,failed,saving,result,summary,rows,total,departments,exportRows}
}
