<script setup>
import { computed, ref } from 'vue'
import { useRouter } from 'vue-router'
import { Present } from '@element-plus/icons-vue'
import { when } from '../domain.js'
import { api, report } from '../api/client.js'
import { useTicket } from '../api/useTicket.js'
import TicketStatus from '../components/TicketStatus.vue'

const router=useRouter()
const {ticket:batch,failure,refresh,endpoint}=useTicket('/claim-batches')
const loading=ref(false), remark=ref('')
const groups=computed(()=>{
  const map=new Map()
  for(const r of batch.value?.records||[]){
    const key=JSON.stringify([r.employee_name,r.employee_no])
    if(!map.has(key)) map.set(key,{key,name:r.employee_name,no:r.employee_no,records:[]})
    map.get(key).records.push(r)
  }
  return [...map.values()]
})
async function confirm(){
  if(loading.value) return
  loading.value=true
  try{
    const quantity=batch.value.records.reduce((sum,item)=>sum+item.quantity,0)
    await ElMessageBox.confirm('确认向 '+batch.value.receiver_name+' 一次发放本批次全部 '+quantity+' 件奖品吗？核销后不可撤销。','确认全部发放',{confirmButtonText:'确认全部发放',type:'warning'})
    const {data}=await api.post(endpoint+'/confirm',{remark:remark.value})
    batch.value={...batch.value,status:'COMPLETED',completed_at:data.completedAt}
    ElMessage.success('整批核销成功')
  }catch(e){
    report(e)
    if(e instanceof Error) await refresh()
  }finally{loading.value=false}
}
</script>
<template>
  <div class="staff-page">
    <header>
      <div class="public-brand"><Present/> 批次核销</div>
      <el-button text @click="router.push('/staff/scan')">返回扫码</el-button>
    </header>
    <main v-if="batch">
      <el-result v-if="batch.status==='COMPLETED'" icon="success" title="该领取批次已完成" :sub-title="when(batch.completed_at)">
        <template #extra><el-button type="primary" @click="router.push('/staff/scan')">继续扫码</el-button></template>
      </el-result>
      <template v-else>
        <div class="verify-heading"><span>待领取批次</span><h1>{{batch.receiver_name}} · {{batch.receiver_employee_no}}</h1><p>实际领取人 · {{batch.activity_name}}</p></div>
        <div v-for="group in groups" :key="group.key" class="verify-card batch-group">
          <h3>{{group.no===batch.receiver_employee_no && group.name===batch.receiver_name ? '本人领取':'代领'}} · {{group.name}} {{group.no}}</h3>
          <div v-for="record in group.records" :key="record.id" class="batch-prize">
            <span>{{record.activity_name}} · {{record.prize_name}}</span><b>× {{record.quantity}} {{record.unit}}</b>
          </div>
        </div>
        <el-input v-model="remark" type="textarea" :rows="3" maxlength="500" placeholder="本批次备注（选填）"/>
        <el-button class="batch-confirm" type="primary" size="large" :loading="loading" @click="confirm">确认全部发放</el-button>
      </template>
    </main>
    <TicketStatus v-else :failure="failure" @refresh="refresh"/>
  </div>
</template>
<style scoped>
.batch-group{padding:18px 20px}
.batch-group h3{margin:0 0 12px}
.batch-prize{display:flex;justify-content:space-between;padding:10px 0;border-top:1px solid var(--line)}
.batch-prize b{flex:none}
.batch-confirm{width:100%;margin-top:16px}
</style>
