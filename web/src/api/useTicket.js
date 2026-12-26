import { onBeforeUnmount, onMounted, ref } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { pickupRoute, queryRoute, takeClaimContext } from '../claimReturn.js'
import { api, errorMessage, report } from './client.js'

export function useTicket(path) {
  const route=useRoute(),router=useRouter()
  const token=route.params.token
  const context=takeClaimContext(route.path)
  const reselect=()=>router.replace(queryRoute(context,window.history.state?.claimOrigin))
  const pickup={
    department:context?.department || context?.canDepartment,
    manual:context?.canManual,
    verify:!context,
    open:method=>router.replace(pickupRoute(context,window.history.state?.claimOrigin,method))
  }
  const ticket=ref(null),failure=ref(''),checking=ref(false),invalid=ref(false)
  const endpoint=path+'/'+token
  async function refresh() {
    if(checking.value) return
    checking.value=true
    failure.value=''
    invalid.value=false
    try {
      if(!/^[a-f0-9]{48}$/.test(token)) {
        invalid.value=true
        throw new Error('请打开有效的领取凭证')
      }
      ticket.value=(await api.get(endpoint)).data
    } catch(e) {
      ticket.value=null
      invalid.value=invalid.value || [400,404,409].includes(e.response?.status)
      failure.value=errorMessage(e)
    } finally { checking.value=false }
  }
  onMounted(refresh)
  return {ticket,failure,checking,invalid,refresh,endpoint,reselect,pickup}
}

// Only an acknowledged confirmation from this screen authorizes a new handout.
// A completed GET (rescan, competing staff, lost POST response) is a receipt only.
export function useVerification(path) {
  const state=useTicket(path)
  const confirmed=ref(false),loading=ref(false),uncertain=ref(false)
  async function recheck(){
    if(state.checking.value) return
    await state.refresh()
    if(state.ticket.value) uncertain.value=false
  }
  let generation=0
  function restore(event) {
    if(!event.persisted) return
    generation++
    confirmed.value=false
    state.ticket.value=null
    state.refresh()
  }
  onMounted(()=>window.addEventListener('pageshow',restore))
  onBeforeUnmount(()=>{
    generation++
    window.removeEventListener('pageshow',restore)
  })
  async function verify(dialog,body) {
    if(uncertain.value || loading.value || state.checking.value || state.ticket.value?.status!=='WAITING') return
    const current=generation
    loading.value=true
    try {
      await ElMessageBox.confirm(dialog.text,dialog.title,{confirmButtonText:dialog.title,type:'warning'})
      if(current!==generation || state.ticket.value?.status!=='WAITING') return
      const {data}=await api.post(state.endpoint+'/confirm',body)
      if(current!==generation) return
      if(path==='/claims'){
        if(data?.status!=='CLAIMED') throw new Error('请核对核销结果')
        state.ticket.value=data
      }else{
        if(!data?.completedAt || data.count!==state.ticket.value?.records.length) throw new Error('请核对批次核销结果')
        state.ticket.value={...state.ticket.value,status:'COMPLETED',completed_at:data.completedAt}
      }
      confirmed.value=true
    }catch(e){
      if(current!==generation || e==='cancel' || e==='close' || e.response?.status===401) return
      uncertain.value=!e.response || e.response.status>=500
      await state.refresh()
      if(current!==generation) return
      if(state.ticket.value && state.ticket.value.status!=='WAITING') uncertain.value=false
      if(!uncertain.value && state.ticket.value?.status==='WAITING') report(e)
    }finally{loading.value=false}
  }
  return {...state,loading,confirmed,uncertain,recheck,verify}
}
