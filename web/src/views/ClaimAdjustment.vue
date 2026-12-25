<script setup>
import { computed, h, reactive, ref } from 'vue'
import { api, report } from '../api/client.js'
import { quantity } from '../claimRoster.js'
import { when } from '../domain.js'

const props=defineProps({event:{type:Object,required:true}})
const emit=defineEmits(['updated'])
const visible=ref(false),items=ref([]),checked=ref([])
const phase=ref('idle')
const busy=computed(()=>phase.value!=='idle')
const form=reactive({reason:'',claimType:'SELF',actualReceiver:'',actualReceiverNo:''})
const first=computed(()=>items.value[0])
const undo=computed(()=>first.value?.status==='CLAIMED')
const ended=computed(()=>props.event.status==='ENDED')
const title=computed(()=>undo.value?'撤销核销':'手动核销')
const canProxy=computed(()=>props.event.allow_relaxed_proxy===1 ||
  (props.event.allow_department_proxy && props.event.claim_mode==='STAFF_VERIFY'))
const chosen=computed(()=>items.value.filter(r=>checked.value.includes(r.id)))
const total=computed(()=>quantity(chosen.value))
const impact=computed(()=>{
  if(!total.value) return '请勾选本次实际签收的奖品。'
  const n=total.value+' 件'
  if(undo.value) return '退回实存 '+n+'，'+(ended.value?'活动已结束，退回后可供其他用途。':'恢复本场预留，员工需重新生成领取码。')
  return ended.value?'活动已结束，将从可用库存扣减 '+n+'。库存不足时整笔取消。':'实存和本场预留将各扣减 '+n+'。'
})
function open(rows){
  if(!rows.length || busy.value) return
  items.value=rows
  checked.value=rows.length===1?[rows[0].id]:[]
  Object.assign(form,{reason:'',claimType:'SELF',actualReceiver:'',actualReceiverNo:''})
  visible.value=true
}
function review(payload){
  const person=first.value
  const proxy=undo.value?person.claim_type==='PROXY':payload.claimType==='PROXY'
  const receiver=undo.value?person.actual_receiver:payload.actualReceiver
  const receiverNo=undo.value?person.actual_receiver_no:payload.actualReceiverNo
  return h('div',{class:'claim-review'},[
    h('strong',person.employee_name+' · '+person.employee_no),
    proxy && h('p','代领人　'+receiver+' · '+receiverNo),
    h('ul',chosen.value.map(r=>h('li',[h('span',r.prize_name),h('b','× '+r.quantity)]))),
    h('p',impact.value)
  ])
}
async function submit(){
  if(busy.value || !chosen.value.length) return
  if(!form.reason.trim()) return ElMessage.warning('请填写操作原因')
  const proxy=!undo.value && form.claimType==='PROXY'
  if(proxy && (!form.actualReceiver.trim() || !form.actualReceiverNo.trim() || form.actualReceiverNo.trim()===first.value.employee_no))
    return ElMessage.warning('请核对代领人的姓名和工号')
  const action=undo.value?'UNDO':'CLAIM'
  const activityId=props.event.id
  const payload={action,activityStatus:props.event.status,
    rows:chosen.value.map(r=>({id:r.id,revision:r.claim_revision})),reason:form.reason.trim(),
    ...(proxy?{claimType:'PROXY',actualReceiver:form.actualReceiver.trim(),actualReceiverNo:form.actualReceiverNo.trim()}:{})}
  phase.value='review'
  try{
    await ElMessageBox.confirm(review(payload),'确认'+title.value,{
      confirmButtonText:'确认'+title.value,cancelButtonText:'返回核对',type:'warning',
      confirmButtonType:undo.value?'danger':'primary',customClass:'claim-confirm'
    })
    if(activityId!==props.event.id || payload.activityStatus!==props.event.status) throw new Error('活动已变动，请重新核对')
    phase.value='submitting'
    const {data}=await api.post('/activities/'+activityId+'/claim-adjustments',{...payload,requestId:crypto.randomUUID()})
    if(data?.action!==action || data.count!==payload.rows.length || data.quantity!==total.value) throw new Error('请刷新后核对核销状态')
    visible.value=false
    ElMessage.success((undo.value?'已撤销核销':'已手动核销')+' '+data.quantity+' 件，库存已同步')
    emit('updated')
  }catch(e){
    if(e==='cancel' || e==='close') return
    // Never offer a blind retry when the response might have been lost.
    if(!e.response || e.response.status===409 || e.response.status>=500){
      visible.value=false
      emit('updated')
    }
    report(e)
  }finally{phase.value='idle'}
}
defineExpose({open})
</script>
<template>
  <el-dialog v-model="visible" :title="title" width="508px" top="6vh" destroy-on-close
    :show-close="!busy" :close-on-click-modal="false" :close-on-press-escape="!busy">
    <div v-if="first" class="adjust">
      <div class="person">
        <small>{{event.name}} · {{ended?'已结束':'进行中'}}</small>
        <b>{{first.employee_name}} · {{first.employee_no}}</b>
        <span>{{first.department || '未填写部门'}}</span>
      </div>
      <div v-if="undo" class="receipt">
        <b>{{first.prize_name}} × {{first.quantity}}</b>
        <p>{{first.claim_type==='PROXY'?'代领人':'领取人'}}　{{first.actual_receiver}} · {{first.actual_receiver_no}}</p>
        <p>核销人　{{first.staff_name}} · {{when(first.claimed_time)}}</p>
        <p v-if="first.claim_batch_id">仅撤销本条，原批次 #{{first.claim_batch_id}} 的其他奖品保持已领取。</p>
      </div>
      <div v-else>
        <div class="item-head"><strong>本次已发放的奖品</strong>
          <button v-if="items.length>1" type="button" :disabled="busy" @click="checked=checked.length===items.length?[]:items.map(r=>r.id)">
            {{checked.length===items.length?'取消全选':'全部选中'}}
          </button>
        </div>
        <div class="item-list">
          <label v-for="r in items" :key="r.id">
            <input v-if="items.length>1" v-model="checked" type="checkbox" :value="r.id" :disabled="busy"/>
            <span>{{r.prize_name}}</span><b>× {{r.quantity}}</b>
          </label>
        </div>
        <el-radio-group v-if="canProxy" v-model="form.claimType" :disabled="busy" aria-label="实际领取方式">
          <el-radio value="SELF">本人领取</el-radio><el-radio value="PROXY">他人代领</el-radio>
        </el-radio-group>
        <p v-else>仅限本人领取</p>
        <div v-if="form.claimType==='PROXY'" class="receiver">
          <el-input v-model.trim="form.actualReceiver" :disabled="busy" maxlength="100" placeholder="代领人姓名" autocomplete="off"/>
          <el-input v-model.trim="form.actualReceiverNo" :disabled="busy" maxlength="80" placeholder="代领人工号" autocomplete="off"/>
          <small v-if="!event.allow_relaxed_proxy">仅可补录本场名单中同部门的代领人。</small>
        </div>
      </div>
      <div class="reason"><label for="claim-reason">操作原因（必填）</label>
        <el-input id="claim-reason" v-model="form.reason" type="textarea" :rows="2" maxlength="300" show-word-limit :disabled="busy"
          :placeholder="undo?'如误扫，已确认未发放或实物已收回':'如现场已发放，依据纸质签收表补录'"/>
      </div>
      <div class="impact" :class="{warning:undo || ended}" role="status">
        <b>{{impact}}</b>
        <p>涉及的旧领取码将失效。{{undo?'请确认实物未发放或已收回。':'仅补录已发放的奖品，请勿重复发放。'}}</p>
      </div>
    </div>
    <template #footer>
      <el-button :disabled="busy" @click="visible=false">取消</el-button>
      <el-button :type="undo?'danger':'primary'" :disabled="busy || !total || !form.reason.trim()" :loading="phase==='submitting'" @click="submit">
        {{title}}{{total?' '+total+' 件':''}}
      </el-button>
    </template>
  </el-dialog>
</template>
<style scoped>
.adjust,.receipt,.person,.reason {display:grid;gap:6px;line-height:1.6;overflow-wrap:anywhere;min-width:0}
.adjust {gap:14px;color:#304567;grid-template-columns:minmax(0,1fr)}
.adjust b,.adjust strong,.reason {color:var(--navy);font-weight:600}
.person {padding:12px 15px;background:#f2f7ff;border-radius:12px;gap:1px}
.person b {font-size:18px}
.person small {font-size:13px;color:#40649e}
.item-head,.item-list label {display:flex;gap:10px;align-items:center;justify-content:space-between}
.item-head button {color:var(--primary);padding:4px}
.item-list {max-height:23vh;overflow:auto;margin:4px 0}
.item-list label {padding:9px 3px;border-bottom:1px solid #e5edf9}
.item-list label span {flex:1}
.item-list input {width:18px;height:18px;accent-color:var(--primary);flex-shrink:0}
.receiver {display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:8px}
.receiver small {grid-column:1/-1}
.reason :deep(textarea) {font-size:14px;font-weight:400}
.impact {background:#f0f6ff;border-radius:10px;padding:10px 12px;font-size:13px}
.impact.warning {background:#fff6e6}
.impact.warning b {color:#935113}
</style>
<style>
.claim-confirm .el-message-box__container {align-items:flex-start}
.claim-confirm .el-message-box__message {flex:1}
.claim-review {display:flex;flex-direction:column;max-height:inherit;gap:9px;line-height:1.6}
.claim-review p {text-wrap:balance}
.claim-review strong {font-size:15px;color:var(--navy)}
.claim-review ul {list-style:none;margin:0;padding:9px 12px;border-radius:9px;background:#f2f7ff;min-height:42px;max-height:24vh;overflow:auto}
.claim-review li {display:flex;justify-content:space-between;gap:10px}
.claim-review li+li {border-top:1px solid var(--line);padding-top:6px;margin-top:6px}
.claim-review li b {white-space:nowrap;color:var(--navy)}
</style>
