<script setup>
import { reactive, watch } from 'vue'
import { useRouter } from 'vue-router'
import { Present } from '@element-plus/icons-vue'
import { useVerification } from '../api/useTicket.js'
import TicketStatus from '../components/TicketStatus.vue'
import VerificationResult from '../components/VerificationResult.vue'

const router=useRouter()
const {ticket:record,failure,invalid,refresh,loading,confirmed,uncertain,recheck,checking,verify}=useVerification('/claims')
const form=reactive({claimType:'SELF',actualReceiver:'',actualReceiverNo:'',remark:''})
watch(record,current=>{
  if(current?.allow_relaxed_proxy!==1) Object.assign(form,{claimType:'SELF',actualReceiver:'',actualReceiverNo:''})
})
function confirm(){
  const proxy=form.claimType==='PROXY'
  if(proxy && record.value.allow_relaxed_proxy!==1) return ElMessage.warning('本场单笔码仅限本人领取')
  if(proxy && (!form.actualReceiver || !form.actualReceiverNo)) return ElMessage.warning('请补充实际领取人姓名和工号')
  const recipient=proxy?form.actualReceiver:record.value.employee_name
  const text='确认向 '+recipient+' 发放“'+record.value.prize_name+' × '+record.value.quantity+' '+record.value.unit+'”吗？如有误请联系管理员撤销核销。'
  return verify({text,title:'确认发放'},proxy?{...form}:{claimType:'SELF',remark:form.remark})
}
</script>
<template>
  <div class="staff-page">
    <header>
      <div class="public-brand"><Present/> 核销确认</div>
      <el-button text @click="router.push('/staff/scan')">返回扫码</el-button>
    </header>
    <div v-if="uncertain && !invalid" class="no-results" role="alert">
      <h2>核销结果待确认，请暂停发放</h2>
      <p>连接中断，请重新核对记录。请勿重复发放。</p>
      <el-button type="primary" :loading="checking || loading" @click="recheck">重新核对</el-button>
    </div>
    <main v-else-if="record">
      <VerificationResult v-if="record.status==='CLAIMED'" :confirmed="confirmed" :time="record.created_time || record.claimed_time" :staff="record.staff_name"/>
      <TicketStatus v-else-if="record.activity_status!=='ACTIVE' || record.claim_mode!=='STAFF_VERIFY'" invalid staff failure="活动状态或领取方式已更新，请重新查询"/>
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
          <el-radio-group v-if="record.allow_relaxed_proxy===1" v-model="form.claimType" :disabled="loading"><el-radio-button value="SELF">本人领取</el-radio-button><el-radio-button value="PROXY">他人代领</el-radio-button></el-radio-group>
          <p v-else class="limited-pickup">单笔码仅限本人领取。<span v-if="record.allow_department_proxy">代领同部门奖品，请让领取人使用“一键代领”生成统一领取码。</span></p>
          <div v-if="record.allow_relaxed_proxy===1 && form.claimType==='PROXY'" class="proxy-fields">
            <el-input v-model.trim="form.actualReceiver" size="large" placeholder="实际领取人姓名" maxlength="100"/>
            <el-input v-model.trim="form.actualReceiverNo" size="large" placeholder="实际领取人工号" maxlength="80"/>
          </div>
          <el-input v-model="form.remark" type="textarea" :rows="3" maxlength="500" placeholder="备注（选填）"/>
          <el-button type="primary" size="large" :loading="loading" @click="confirm">确认发放</el-button>
        </div>
      </template>
    </main>
    <TicketStatus v-else :failure="failure" :invalid="invalid" staff @refresh="refresh"/>
  </div>
</template>
<style scoped>
.limited-pickup{margin:0;padding:12px 15px;background:#e7f1ff;border-radius:12px;color:#184f93;font-size:14px;line-height:1.65}
</style>
