<script setup>
import { computed, ref } from 'vue'
import { useRouter } from 'vue-router'
import { Present } from '@element-plus/icons-vue'
import { when } from '../domain.js'
import { api, report } from '../api/client.js'
import { useTicket } from '../api/useTicket.js'
import PrizeSummary from '../components/PrizeSummary.vue'
import TicketStatus from '../components/TicketStatus.vue'

const router=useRouter()
const {ticket:batch,failure,refresh,endpoint}=useTicket('/claim-batches')
const loading=ref(false), remark=ref('')
const expanded=ref(false),search=ref('')
const groups=computed(()=>{
  const map=new Map()
  for(const r of batch.value?.records||[]){
    const key=JSON.stringify([r.employee_name,r.employee_no])
    if(!map.has(key)) map.set(key,{key,name:r.employee_name,no:r.employee_no,dept:r.department,records:[]})
    map.get(key).records.push(r)
  }
  return [...map.values()]
})
const collapsible=computed(()=>groups.value.length>12)
const matching=computed(()=>{
  const q=search.value.trim().toLowerCase()
  return !q?groups.value:groups.value.filter(g=>g.name.toLowerCase().includes(q) || g.no.toLowerCase().includes(q))
})
async function confirm(){
  if(loading.value) return
  loading.value=true
  try{
    const quantity=batch.value.records.reduce((sum,item)=>sum+item.quantity,0)
    const dept=batch.value.pickup_department
    await ElMessageBox.confirm('确认向 '+(dept?dept+' · ':'')+batch.value.receiver_name+' 一次发放 '+groups.value.length+' 人共 '+quantity+' 件奖品吗？核销后不可撤销。','确认全部发放',{confirmButtonText:'确认全部发放',type:'warning'})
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
        <section v-if="batch.pickup_department" class="pickup-notice"><strong>一键代领 · {{batch.pickup_department}}</strong>
          <p>请核对领取人身份及部门，再发放以下 {{groups.length}} 人的奖品。</p>
        </section>
        <PrizeSummary :records="batch.records" title="备货清单"/>
        <div class="batch-heading">
          <h3>领取明细 · {{groups.length}} 人</h3>
          <el-button v-if="collapsible" text type="primary" :aria-expanded="expanded" aria-controls="batch-details"
            @click="expanded=!expanded;search=''">{{expanded?'收起明细':'展开明细'}}</el-button>
        </div>
        <section v-if="!collapsible || expanded" id="batch-details">
          <template v-if="collapsible">
            <el-input v-model="search" placeholder="按姓名或工号核对" clearable size="large"/>
            <p class="hint">匹配 {{matching.length}} 人，确认发放仍将核销整个批次。</p>
          </template>
          <div v-for="group in matching" :key="group.key" class="verify-card batch-group">
            <h3>{{group.no===batch.receiver_employee_no && group.name===batch.receiver_name ? '本人领取':'代领'}} · {{group.name}} {{group.no}}</h3>
            <p v-if="group.dept && !batch.pickup_department" class="hint">部门（旗下公司） · {{group.dept}}</p>
            <div v-for="record in group.records" :key="record.id" class="batch-prize">
              <span>{{batch.is_global ? record.activity_name+' · ' : ''}}{{record.prize_name}}</span><b>× {{record.quantity}} {{record.unit}}</b>
            </div>
          </div>
        </section>
        <el-input v-model="remark" type="textarea" :rows="3" maxlength="500" placeholder="本批次备注（选填）"/>
        <el-button class="batch-confirm" type="primary" size="large" :loading="loading" @click="confirm">确认全部发放</el-button>
      </template>
    </main>
    <TicketStatus v-else :failure="failure" @refresh="refresh"/>
  </div>
</template>
<style scoped>
.batch-heading{margin:16px 0 12px;display:flex;justify-content:space-between;align-items:center;gap:10px}
.batch-heading h3{margin:0}
.batch-group{padding:13px 17px 6px;overflow-wrap:anywhere}
.staff-page .batch-group{margin:12px 0}
.pickup-notice{border:1px solid #cddffc;border-radius:14px;background:#e7f1ff;padding:14px 17px;margin:18px 0 12px;color:#103e9e;overflow-wrap:anywhere}
.pickup-notice p{font-size:14px;margin:6px 0 0;line-height:1.5;color:#475f81}
.verify-heading{overflow-wrap:anywhere}
.batch-group h3{margin:0 0 8px}
.batch-prize{display:flex;justify-content:space-between;padding:10px 0;border-top:1px solid var(--line)}
.batch-prize{gap:10px}.batch-prize b{flex:none;max-width:44%}
.batch-confirm{width:100%;margin-top:16px}
</style>
