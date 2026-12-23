<script setup>
import { reactive, ref } from 'vue'
import { useRouter } from 'vue-router'
import { Present } from '@element-plus/icons-vue'
import { when } from '../domain.js'
import { api, report } from '../api/client.js'
import { useTicket } from '../api/useTicket.js'
import TicketStatus from '../components/TicketStatus.vue'

const router=useRouter()
const {ticket:record,failure,refresh,endpoint}=useTicket('/claims')
const loading=ref(false)
const form=reactive({claimType:'SELF',actualReceiver:'',actualReceiverNo:'',remark:''})
async function confirm(){
  if(loading.value) return
  if(form.claimType==='PROXY' && (!form.actualReceiver || !form.actualReceiverNo)) return ElMessage.warning('请补充实际领取人姓名和工号')
  loading.value=true
  try {
    const recipient=form.claimType==='PROXY'?form.actualReceiver:record.value.employee_name
    await ElMessageBox.confirm('确认向 '+recipient+' 发放“'+record.value.prize_name+' × '+record.value.quantity+' '+record.value.unit+'”吗？核销后不可撤销。','确认发放',{confirmButtonText:'确认发放',type:'warning'})
    record.value=(await api.post(endpoint+'/confirm',form)).data
    ElMessage.success('核销成功')
  } catch(e){
    report(e)
    if(e instanceof Error) await refresh()
  } finally { loading.value=false }
}
</script>
<template>
  <div class="staff-page">
    <header>
      <div class="public-brand"><Present/> 核销确认</div>
      <el-button text @click="router.push('/staff/scan')">返回扫码</el-button>
    </header>
    <main v-if="record">
      <el-result v-if="record.status==='CLAIMED'" icon="success" title="该奖品已核销" :sub-title="when(record.created_time || record.claimed_time)+' · '+(record.staff_name || '')">
        <template #extra><el-button type="primary" @click="router.push('/staff/scan')">继续扫码</el-button></template>
      </el-result>
      <div v-else-if="record.activity_status!=='ACTIVE' || record.claim_mode!=='STAFF_VERIFY'" class="no-results">活动状态或领取方式已更新，请重新查询</div>
      <template v-else>
        <div class="verify-heading"><span>待领取</span><h1>请核对中奖信息</h1><p>{{ record.activity_name }}</p></div>
        <div class="verify-card">
          <dl>
            <div><dt>员工姓名</dt><dd>{{ record.employee_name }}</dd></div>
            <div><dt>员工工号</dt><dd>{{ record.employee_no }}</dd></div>
            <div><dt>部门（旗下公司）</dt><dd>{{ record.department || '—' }}</dd></div>
          </dl>
          <div class="verify-prize"><span><Present/></span><div><small>发放奖品</small><h2>{{record.prize_name}}</h2><p>数量 × {{record.quantity}} {{record.unit}}</p></div></div>
        </div>
        <div class="claim-form">
          <h3>领取方式</h3>
          <el-radio-group v-model="form.claimType"><el-radio-button value="SELF">本人领取</el-radio-button><el-radio-button value="PROXY">他人代领</el-radio-button></el-radio-group>
          <div v-if="form.claimType==='PROXY'" class="proxy-fields">
            <el-input v-model.trim="form.actualReceiver" size="large" placeholder="实际领取人姓名" maxlength="100"/>
            <el-input v-model.trim="form.actualReceiverNo" size="large" placeholder="实际领取人工号" maxlength="80"/>
          </div>
          <el-input v-model="form.remark" type="textarea" :rows="3" maxlength="500" placeholder="备注（选填）"/>
          <el-button type="primary" size="large" :loading="loading" @click="confirm">确认发放</el-button>
        </div>
      </template>
    </main>
    <TicketStatus v-else :failure="failure" @refresh="refresh"/>
  </div>
</template>
