import { onMounted, ref } from 'vue'
import { useRoute } from 'vue-router'
import { api, errorMessage } from './client.js'

export function useTicket(path) {
  const token=useRoute().params.token
  const ticket=ref(null),failure=ref(''),checking=ref(false)
  const endpoint=path+'/'+token
  async function refresh() {
    if(checking.value) return
    checking.value=true
    failure.value=''
    try {
      if(!/^[a-f0-9]{48}$/.test(token)) throw new Error('请打开有效的领取凭证')
      ticket.value=(await api.get(endpoint)).data
    } catch(e) {
      ticket.value=null
      failure.value=errorMessage(e)
    } finally { checking.value=false }
  }
  onMounted(refresh)
  return {ticket,failure,checking,refresh,endpoint}
}
