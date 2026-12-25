<script setup>
import { computed,defineAsyncComponent,onMounted,reactive,ref } from 'vue'
import { useRoute,useRouter } from 'vue-router'
import { Box, Present,Search,User,Delete } from '@element-plus/icons-vue'
import PickupAction from '../components/PickupAction.vue'
import { api,report } from '../api/client.js'
import { isQueryConnectionError, reportPrizeQuery } from '../api/prizeQuery.js'
import { when,stateName } from '../domain.js'
import { ticketRoute, takeClaimContext } from '../claimReturn.js'
const DepartmentPickup=defineAsyncComponent(()=>import('./DepartmentPickup.vue'))
const pickupOptions=ref([]),picking=ref(false),pickupHint=ref(''),globalManual=ref(false)
const route=useRoute(),router=useRouter()
const token=route.params.token
const global=!token
const ev=ref(null),found=ref(false),rows=ref([]),searched=ref(false),busy=ref(false),failed=ref('')
const form=reactive({employeeName:'',employeeNo:'',activityToken:token})
const proxyDialog=ref(false),proxyPeople=ref([]),draft=ref([])
const own=computed(()=>rows.value.filter(r=>r.status==='WAITING'))
const all=computed(()=>[...own.value,...proxyPeople.value.flatMap(p=>p.records)])
const amount=computed(()=>all.value.reduce((s,r)=>s+r.quantity,0))
const open=computed(()=>global||ev.value?.status==='ACTIVE')
const self=computed(()=>!global && ev.value?.claim_mode==='SELF_CLAIM')
const canProxy=computed(()=>global?globalManual.value:ev.value?.allow_relaxed_proxy===1)
const departmentOpen=computed(()=>global || (open.value && !self.value && ev.value?.allow_department_proxy===true))
const groups=computed(()=>[{employeeName:form.employeeName,employeeNo:form.employeeNo,records:rows.value},...proxyPeople.value])
const receiver=()=>({receiverName:form.employeeName,receiverEmployeeNo:form.employeeNo,activityToken:token})
const prefix=global?'/public/global-':'/public/'
const emptyPerson=()=>({employeeName:'',employeeNo:''})
const resumePickup=ref(false),outdated=ref(false),continuing=ref('')
const ticketAccess=()=>({department:pickupOptions.value.length>0,manual:found.value && canProxy.value && open.value})
onMounted(async()=>{
  const context=takeClaimContext(route.path)
  if(context) Object.assign(form,{employeeName:context.employeeName,employeeNo:context.employeeNo})
  await loadActivity()
  if(!context || !open.value) return
  if(context.continuing) continuing.value=context.manual?'manual':context.department?'department':'verify'
  if(!form.employeeName || !form.employeeNo) return
  resumePickup.value=context.department && departmentOpen.value
  await query(resumePickup.value)
  if(!picking.value) resumePickup.value=false
})
async function loadActivity(){
  if(global || busy.value) return
  busy.value=true
  try{
    ev.value=(await api.get('/activities/public/'+token)).data
    failed.value=''
  }catch(e){
    failed.value=isQueryConnectionError(e)?'网络连接失败，请恢复网络后重试。':'无法打开活动，请核对领取链接。'
    await reportPrizeQuery(e)
  }finally{busy.value=false}
}
async function query(wantsPickup=false) {
  if(busy.value) return
  if(!form.employeeName || !form.employeeNo) return ElMessage.warning('请填写姓名和工号')
  busy.value=true
  try {
    pickupHint.value=''
    const {data}=await api.post(prefix+'query',{...form})
    outdated.value=false
    pickupOptions.value=data.pickupOptions || []
    globalManual.value=data.canRelaxedProxy===true
    if(wantsPickup && !continuing.value && !pickupOptions.value.length){
      pickupHint.value='暂时无法代领。请核对姓名、工号，并确认本场已开放部门代领且名单已填写部门。'
      return
    }
    rows.value=data.records
    found.value=data.employeeExists
    if(!global) ev.value=data.activity
    proxyPeople.value=[]
    searched.value=true
    const next=continuing.value
    const department=pickupOptions.value.length>0 && departmentOpen.value
    const manual=found.value && canProxy.value && open.value
    continuing.value=''
    if(next==='manual' && manual) addPeople()
    else if((wantsPickup || next==='verify' || next==='department') && department) {
      resumePickup.value=Boolean(next) || resumePickup.value
      picking.value=true
    }else if(next==='verify' && manual) addPeople()
    else if(next) pickupHint.value='当前无法代领，请核对本人信息或联系现场工作人员。'
    window.scrollTo(0,0)
  }catch(e){await reportPrizeQuery(e)}finally{busy.value=false}
}
function addPeople(){
  draft.value=[emptyPerson()]
  proxyDialog.value=true
}
async function addProxy() {
  if(busy.value) return
  const people=draft.value.filter(p=>p.employeeName || p.employeeNo)
  if(!people.length || people.some(p=>!p.employeeName || !p.employeeNo)) return ElMessage.warning('请填写完整的代领信息')
  if(people.length+proxyPeople.value.length>50) return ElMessage.warning('最多为 50 位员工代领')
  if(people.some(p=>proxyPeople.value.some(v=>v.employeeName===p.employeeName && v.employeeNo===p.employeeNo))) return ElMessage.warning('代领清单已有这位员工')
  busy.value=true
  try{
    const {data}=await api.post(prefix+'proxy-query-batch',{...receiver(),people})
    proxyPeople.value.push(...data.people)
    proxyDialog.value=false
  }catch(e){await reportPrizeQuery(e)}finally{busy.value=false}
}
async function submitBatch(){
  if(busy.value || !all.value.length) return
  busy.value=true
  try{
    await ElMessageBox.confirm('合计 '+all.value.length+' 条、'+amount.value+' 件奖品，含 '+proxyPeople.value.length+' 位代领对象。'+(self.value?'请确认已实际收到全部奖品，如需更正，请联系管理员。':'请向现场工作人员展示生成的二维码。'),self.value?'确认签收':'生成统一二维码',{confirmButtonText:self.value?'确认签收全部':'生成二维码',cancelButtonText:'返回核对'})
    const {data}=await api.post(prefix+'claim-batches',{...receiver(),recordIds:all.value.map(r=>r.id),
      recordRevisions:Object.fromEntries(all.value.map(r=>[r.id,r.claim_revision])),claimMode:ev.value?.claim_mode,
      proxyPeople:proxyPeople.value.map(p=>({employeeName:p.employeeName,employeeNo:p.employeeNo}))})
    await router.push(ticketRoute('/batch/'+data.batchToken,form,undefined,ticketAccess()))
  } catch(e){
    if(e.response?.status===409) outdated.value=true
    report(e)
  }finally{busy.value=false}
}
function reset(){
  continuing.value=''
  pickupOptions.value=[];picking.value=false;pickupHint.value='';outdated.value=false;resumePickup.value=false
  rows.value=[];proxyPeople.value=[];searched.value=false;found.value=false
}
</script>
<template>
  <div class="mobile-flow">
    <header class="public-header"><router-link to="/" class="public-brand"><Present/>{{global?'跨活动统一领奖':'活动领奖'}}</router-link><router-link to="/">返回首页</router-link></header>
    <main class="query-main">
      <div v-if="failed" class="no-results" role="alert">
        {{failed}}
        <el-button class="full-action" :loading="busy" @click="loadActivity">重新加载活动</el-button>
      </div>
      <DepartmentPickup v-else-if="picking" :person="form" :options="pickupOptions" :resume="resumePickup" @close="picking=false;resumePickup=false"/>
      <div v-else-if="outdated" class="no-results" role="alert">
        领取清单需要重新核对，请刷新后再选择奖品。
        <el-button class="full-action" type="primary" :loading="busy" @click="query()">重新选择奖品</el-button>
        <el-button link class="full-action" :disabled="busy" @click="reset">返回重新查询</el-button>
      </div>
      <template v-else-if="!searched">
        <div class="query-intro">
          <img class="mascot" src="/stickers/stock.webp" alt="立小麒抱着奖品" width="112" height="112"/>
          <h1>{{global?'查询我的奖品':ev?.name||'活动领奖'}}</h1>
          <p>{{global?'一次查询所有进行中的活动，凭统一二维码现场领取':ev?.description||'输入姓名和工号，查询本场活动奖品'}}</p>
          <el-tag v-if="ev && !open" type="info">{{stateName[ev.status]}}</el-tag>
        </div>
        <form class="query-form" @submit.prevent="query()">
          <p v-if="continuing" class="pickup-hint">请先核对本人的姓名和工号，再选择要代领的奖品。</p>
          <label for="employee">姓名</label><el-input id="employee" v-model.trim="form.employeeName" :disabled="busy" @input="pickupHint=''" maxlength="100" size="large" placeholder="请输入真实姓名" :prefix-icon="User" autocomplete="off"/>
          <label for="number">工号</label><el-input id="number" v-model.trim="form.employeeNo" :disabled="busy" @input="pickupHint=''" maxlength="80" size="large" placeholder="请输入员工工号" autocomplete="off"/>
          <el-button type="primary" size="large" :loading="busy" :disabled="!global && !ev" native-type="submit" :icon="Search">{{continuing?'验证后继续代领':'查询我的奖品'}}</el-button>
          <PickupAction v-if="departmentOpen && !continuing" :disabled="busy" @open="query(true)"/>
          <p v-if="pickupHint" class="pickup-hint" role="alert">{{pickupHint}}</p>
        </form>
      </template>
      <template v-else>
        <p v-if="pickupHint" class="pickup-hint" role="alert">{{pickupHint}}</p>
        <div v-if="!found && !pickupOptions.length" class="no-results"><img class="mascot" src="/stickers/check.webp" width="108" height="108" alt=""/>暂无中奖记录，请核对姓名和工号</div>
        <template v-else>
          <div class="result-heading">
            <h1>{{form.employeeName}}，待领 {{amount}} 件</h1>
            <p>{{!open?'活动未开放，仅供查看':!amount?'本人暂无待领奖品':self?'实际领取后请确认签收':'请在领取现场展示二维码'}}</p>
          </div>
          <PickupAction v-if="pickupOptions.length" :disabled="busy" @open="resumePickup=true;picking=true"/>
          <el-button v-if="found && canProxy && open" class="full-action" size="large" :disabled="busy" @click="addPeople">{{proxyPeople.length?'继续添加代领对象':'按姓名和工号代领'}}</el-button>
          <section v-for="(person,index) in groups" :key="person.employeeNo+'-'+index" class="claim-group" :class="{'proxy-group':index}">
            <h3>{{index?'代领':'本人'}} · {{person.employeeName}} {{person.employeeNo}}
              <el-button v-if="index" link type="danger" @click="proxyPeople.splice(index-1,1)">移除</el-button>
            </h3>
            <p v-if="!person.records.length" class="hint">本人暂无待领取物品</p>
            <article v-for="record in person.records" :key="record.id" class="prize-ticket compact">
              <div><span class="gift-icon"><Box/></span><section>
                <small>{{record.activity_name}} · {{record.status==='WAITING'?'待领取':'已领取'}}</small>
                <h2>{{record.prize_name}} × {{record.quantity}} {{record.unit}}</h2>
                <p v-if="record.status==='CLAIMED'">{{record.claim_type==='PROXY'?'由 '+record.actual_receiver+' 代领':'本人领取'}} · {{when(record.claimed_time)}}</p>
              </section></div>
              <el-button v-if="!global && !index && !self && open && record.claim_token" @click="router.push(ticketRoute('/ticket/'+record.claim_token,form,undefined,ticketAccess()))">展示单笔领取码</el-button>
            </article>
          </section>
          <el-button v-if="open && all.length" class="full-action" type="primary" size="large" :loading="busy" @click="submitBatch">{{self?'确认签收全部':'生成统一领取二维码'}}</el-button>
        </template>
        <el-button link class="full-action" :disabled="busy" @click="reset">返回重新查询</el-button>
      </template>
      <el-dialog v-model="proxyDialog" title="添加代领对象" width="465px">
        <div v-for="(p,n) in draft" :key="n" class="proxy-row">
          <el-input v-model.trim="p.employeeName" placeholder="姓名" maxlength="100"/>
          <el-input v-model.trim="p.employeeNo" placeholder="工号" maxlength="80"/>
          <el-button :disabled="draft.length===1" :icon="Delete" text aria-label="移除代领对象" @click="draft.splice(n,1)"/>
        </div>
        <el-button link type="primary" :disabled="draft.length>=50" @click="draft.push(emptyPerson())">再添加一人</el-button>
        <template #footer><el-button @click="proxyDialog=false">取消</el-button><el-button type="primary" :loading="busy" @click="addProxy">查询并添加</el-button></template>
      </el-dialog>
    </main>
  </div>
</template>
<style scoped>
.pickup-hint {font-size:13px;line-height:1.65;margin:12px 0 0;color:var(--muted)}
.pickup-hint[role=alert] {color:var(--error)}
</style>
