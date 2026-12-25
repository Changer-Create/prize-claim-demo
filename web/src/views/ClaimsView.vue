<script setup>
import {computed,inject,onBeforeUnmount,ref,watch} from 'vue'
import {useRoute,useRouter} from 'vue-router'
import {Search,Refresh,Download} from '@element-plus/icons-vue'
import {api,report} from '../api/client.js'
import {exportBook} from '../api/excel.js'
import {when} from '../domain.js'
import {departmentLabel} from '../department.js'
import {waitingPeople,progress,modeName,matches,quantity,waitingBook,issuedBook,adjustmentBook} from '../claimRoster.js'
import ClaimAdjustment from './ClaimAdjustment.vue'

const {selected:event,loadActivities}=inject('events')
const route=useRoute(),router=useRouter()
const base='/activities/'+event.value?.id
const tabs={issued:'已领明细',waiting:'未领名单',history:'调整记录'}
const view=computed(()=>['waiting','history'].includes(route.query.view)?route.query.view:'issued')
const all=ref([]),history=ref([]),loading=ref(false),failed=ref(false),loaded=ref(false),adjustment=ref()
const keyword=ref(''),department=ref(''),status=ref(''),page=ref(1),size=30
const waiting=computed(()=>waitingPeople(all.value))
const issued=computed(()=>all.value.filter(r=>r.status==='CLAIMED'))
const completed=computed(()=>{
  const unfinished=new Set(all.value.filter(r=>r.status!=='CLAIMED').map(r=>r.employee_no))
  return new Set(issued.value.map(r=>r.employee_no).filter(no=>!unfinished.has(no))).size
})
const partial=computed(()=>waiting.value.filter(p=>p.partial).length)
const pending=computed(()=>quantity(all.value.filter(r=>r.status==='PENDING')))
const data=computed(()=>({waiting:waiting.value,issued:issued.value,history:history.value})[view.value])
const options=computed(()=>({
  waiting:{NONE:'全部未领',PART:'部分已领'},issued:{SELF:'本人领取',PROXY:'代领',MANUAL:'后台手动核销'},
  history:{CLAIM:'手动核销',UNDO:'撤销核销'}
})[view.value])
const departments=computed(()=>[...new Set(data.value.flatMap(r=>r.departments||[r.department]).filter(Boolean))].sort((a,b)=>a.localeCompare(b,'zh-CN')))
const filtered=computed(()=>data.value.filter(r=>{
  if(department.value && !(r.departments||[r.department]).includes(department.value)) return false
  if(status.value){
    if(view.value==='waiting' && (r.partial?'PART':'NONE')!==status.value) return false
    if(view.value==='issued' && (status.value==='MANUAL'?!r.manual_claim:r.claim_type!==status.value)) return false
    if(view.value==='history' && r.action!==status.value) return false
  }
  return matches(keyword.value,r.employee_name,r.employee_no,r.department,r.prizes||r.prize_name,
    r.actual_receiver,r.actual_receiver_no,r.staff_name,r.actor,r.reason)
}))
const visible=computed(()=>filtered.value.slice((page.value-1)*size,page.value*size))
const canAdjust=computed(()=>['ACTIVE','ENDED'].includes(event.value?.status) && !loading.value && !failed.value)
const resultCount=computed(()=>filtered.value.length+(view.value==='waiting'?' 人':' 条')+
  (view.value==='history'?'':' · '+quantity(filtered.value)+' 件'))

let sequence=0
async function load(refreshEvent=false){
  if(!event.value) return
  const request=++sequence
  loading.value=true
  failed.value=false
  try{
    const [register,changes]=await Promise.all([api.get(base+'/claim-register'),
      view.value==='history'?api.get(base+'/claim-adjustments'):null,
      refreshEvent?loadActivities():null])
    if(request!==sequence) return
    all.value=[...register.data.records,...register.data.pending.map(r=>({...r,status:'PENDING'}))]
    history.value=changes?.data||[]
    loaded.value=true
    if(!departments.value.includes(department.value)) department.value=''
    page.value=Math.min(page.value,Math.max(1,Math.ceil(filtered.value.length/size)))
  }catch(e){
    if(request!==sequence) return
    all.value=[];history.value=[];failed.value=true;loaded.value=false
    report(e)
  }finally{if(request===sequence) loading.value=false}
}
function select(key){
  if(view.value!==key) return router.replace({path:'/admin/claims',query:key==='issued'?{}:{view:key}})
  clearFilters()
}
async function filterPeople(key){
  await select('waiting')
  status.value=key
}
function clearFilters(){department.value=status.value=keyword.value='';page.value=1}
watch([department,status,keyword],()=>{page.value=1})
watch(view,()=>{clearFilters();load()},{immediate:true})
onBeforeUnmount(()=>{sequence++})
function download(){
  const book=view.value==='waiting'?waitingBook(filtered.value):
    view.value==='history'?adjustmentBook(filtered.value):issuedBook(event.value.name,filtered.value)
  exportBook(tabs[view.value]+'-'+event.value.name,...book).catch(report)
}
</script>
<template>
  <section class="claim-register">
    <div class="page-heading">
      <h1>领取记录</h1>
      <div v-if="event" class="actions">
        <el-button :icon="Refresh" :loading="loading" @click="load(true)">刷新</el-button>
        <el-button type="primary" :icon="Download" :disabled="loading || !filtered.length" @click="download">导出{{tabs[view]}}</el-button>
      </div>
    </div>
    <div v-if="!event" class="panel no-results"><p>请先创建并选择活动</p><router-link to="/admin/activities">前往活动管理</router-link></div>
    <template v-else>
      <div v-if="loaded" class="progress-cards">
        <button class="panel due" :aria-pressed="view==='waiting' && !status" @click="select('waiting')">
          <span>还有奖品未领</span><b>{{waiting.length}}<em> 人</em></b><small>共 {{quantity(waiting)}} 件</small>
        </button>
        <button class="panel" :aria-pressed="view==='waiting' && status==='NONE'" @click="filterPeople('NONE')">
          <span>全部未领</span><b>{{waiting.length-partial}}<em> 人</em></b>
        </button>
        <button class="panel" :aria-pressed="view==='waiting' && status==='PART'" @click="filterPeople('PART')">
          <span>部分已领</span><b>{{partial}}<em> 人</em></b>
        </button>
        <div class="panel">
          <span>全部领完</span><b>{{completed}}<em> 人</em></b><small>全场已领 {{quantity(issued)}} 件</small>
        </div>
      </div>
      <div class="panel content-panel" v-loading="loading">
        <nav aria-label="领取明细">
          <button v-for="(label,key) in tabs" :key="key" :aria-pressed="key===view" @click="select(key)">{{label}}</button>
        </nav>
        <div class="filters">
          <el-input v-model="keyword" :prefix-icon="Search" clearable placeholder="搜索姓名、工号、部门或奖品"/>
          <el-select v-model="department" filterable clearable placeholder="全部部门" aria-label="按部门筛选">
            <el-option v-for="d in departments" :key="d" :value="d" :label="d"/>
          </el-select>
          <el-select v-model="status" clearable :placeholder="view==='waiting'?'全部进度':view==='issued'?'全部方式':'全部操作'" aria-label="筛选领取记录">
            <el-option v-for="(label,key) in options" :key="key" :label="label" :value="key"/>
          </el-select>
          <span aria-live="polite">共 {{resultCount}}</span>
          <button v-if="keyword || department || status" class="link-btn" @click="clearFilters">清除筛选</button>
        </div>
        <div v-if="failed" role="alert" class="no-results">读取失败，请刷新后核对名单。<el-button @click="load(true)">重新加载</el-button></div>
        <template v-else-if="loaded">
          <p v-if="event.status==='ENDED' && view!=='history'" class="notice">活动已结束，预留已释放。补录会检查可用库存，撤销后实物回到可用库存。</p>
          <p v-else-if="event.status==='NOT_STARTED' && view!=='history'" class="notice">活动尚未开始，暂时不能调整核销。</p>
          <p v-if="pending && view!=='history'" class="hint">待分配 {{pending}} 份，未计入现场未领件数。<router-link to="/admin/winners">查看中奖名单</router-link></p>
          <p v-if="!filtered.length" class="no-results">{{data.length?'没有符合筛选条件的记录':view==='waiting'?'本场没有待领取的奖品':view==='issued'?'本场暂无领取记录':'本场暂无手动核销或撤销记录'}}</p>
          <div v-else class="table-wrap">
            <table v-if="view==='waiting'" class="simple-table mobile-rows waiting-list">
              <thead><tr><th>姓名 / 工号</th><th>{{departmentLabel}}</th><th>未领奖品</th><th>剩余件数</th><th>领取进度</th><th>操作</th></tr></thead>
              <tbody><tr v-for="p in visible" :key="p.employee_no">
                <td><b>{{p.employee_name}}</b><small>{{p.employee_no}}</small></td>
                <td data-label="部门 / 公司">{{p.department||'—'}}</td>
                <td data-label="未领奖品"><div class="prizes"><span v-for="r in p.records" :key="r.id">{{r.prize_name}} <b>× {{r.quantity}}</b></span></div></td>
                <td data-label="剩余件数"><b>{{p.quantity}}</b> 件</td>
                <td><span class="chip" :class="p.partial?'hold':'reserved'">{{progress(p)}}</span></td>
                <td class="row-actions">
                  <router-link v-if="p.conflict" to="/admin/winners">工号重名，请核对</router-link>
                  <button v-else-if="canAdjust" @click="adjustment.open(p.records)">手动核销</button><span v-else>—</span>
                </td>
              </tr></tbody>
            </table>
            <table v-else-if="view==='issued'" class="simple-table mobile-rows claims-list">
              <thead><tr><th>姓名 / 工号</th><th>部门 / 公司</th><th>奖品</th><th>数量</th><th>领取人 / 工号</th>
                <th>方式</th><th>领取时间 / 批次</th><th>核销人员</th><th>备注</th><th>操作</th></tr></thead>
              <tbody><tr v-for="r in visible" :key="r.id">
                <td><b>{{r.employee_name}}</b><small>{{r.employee_no}}</small></td>
                <td data-label="部门 / 公司">{{r.department||'—'}}</td><td data-label="奖品">{{r.prize_name}}</td><td data-label="数量">{{r.quantity}}</td>
                <td data-label="领取人">{{r.actual_receiver}}<small>{{r.actual_receiver_no}}</small></td>
                <td data-label="领取方式">{{r.claim_type==='PROXY'?'代领':'本人领取'}}<small>{{modeName(r)}}</small></td>
                <td data-label="领取时间">{{when(r.claimed_time)}}<small v-if="r.claim_batch_id">#{{r.claim_batch_id}}</small></td>
                <td data-label="核销人员">{{r.staff_name}}</td><td class="wrap-note" data-label="备注">{{r.remark||'—'}}</td>
                <td class="row-actions">
                  <button v-if="canAdjust && r.can_undo" class="danger" @click="adjustment.open([r])">撤销核销</button>
                  <span v-else>{{r.can_undo?'—':'无出库流水'}}</span>
                </td>
              </tr></tbody>
            </table>
            <table v-else class="simple-table mobile-rows history-list">
              <thead><tr><th>调整时间 / 操作人</th><th>操作</th><th>员工 / 工号</th><th>奖品及数量</th><th>签收人 / 工号</th><th>原因</th><th>出入库流水</th></tr></thead>
              <tbody><tr v-for="r in visible" :key="r.id">
                <td><b>{{when(r.created_at)}}</b><small>{{r.actor}}</small></td>
                <td><span class="chip" :class="r.action==='CLAIM'?'plus':'hold'">{{r.action==='CLAIM'?'手动核销':'撤销核销'}}</span>
                  <small v-if="r.activity_status==='ENDED'">活动结束后</small></td>
                <td data-label="员工 / 工号">{{r.employee_name}}<small>{{r.employee_no}} · {{r.department||'—'}}</small></td>
                <td data-label="奖品">{{r.prize_name}} × {{r.quantity}}</td>
                <td data-label="签收人">{{r.actual_receiver}}<small>{{r.actual_receiver_no}}</small></td>
                <td class="wrap-note" data-label="原因">{{r.reason}}
                  <small v-if="r.action==='UNDO'">原核销人 {{r.original_staff}} · {{when(r.original_time)}}</small>
                </td>
                <td data-label="出入库流水">#{{r.movement_id}}</td>
              </tr></tbody>
            </table>
          </div>
          <el-pagination v-if="filtered.length>size" v-model:current-page="page" :total="filtered.length" :page-size="size" layout="prev,pager,next"/>
        </template>
      </div>
      <ClaimAdjustment ref="adjustment" :event="event" @updated="load(true)"/>
    </template>
  </section>
</template>
<style scoped>
.progress-cards {display:grid;grid-template-columns:1.15fr 1fr 1fr 1.15fr;gap:14px;margin-bottom:16px}
.progress-cards .panel {display:grid;gap:5px 10px;grid-template-columns:auto 1fr;align-items:baseline;text-align:left;padding:17px 20px;color:#486184;font-size:14px}
.progress-cards span {grid-column:1/-1}
.progress-cards b {font-size:27px;line-height:1.3;color:var(--navy);font-variant-numeric:tabular-nums}
.progress-cards em {font:normal 14px sans-serif}
.progress-cards small {font-size:13px}
.progress-cards button:hover,.progress-cards button[aria-pressed=true] {background:#eff6ff;border-color:#93baff;box-shadow:inset 0 0 0 1px #93baff}
.progress-cards .due b,.progress-cards button[aria-pressed=true] b {color:#1256d6}
nav {display:flex;gap:24px;border-bottom:1px solid var(--line);margin-bottom:20px}
nav button {color:#4b6080;line-height:1.8;font-size:15px;font-weight:600;border-bottom:3px solid transparent;padding:0 1px 11px}
nav button[aria-pressed=true] {border-color:var(--primary);color:var(--primary)}
.filters .link-btn,.hint a {color:var(--primary);font-size:14px}
.notice {color:#85510d;font-size:14px;background:#fff7e7;border-radius:9px;padding:10px 14px;line-height:1.6;margin-bottom:12px}
.prizes {display:flex;gap:4px 12px;flex-wrap:wrap;line-height:1.6}
.prizes b {color:#2457aa;white-space:nowrap}
.chip.reserved {background:#eaf3ff;color:#1454bd}
.simple-table td {overflow-wrap:anywhere}
.simple-table td:is(:nth-child(2),:nth-child(3)),.history-list td {white-space:normal;line-height:1.5}
@media(min-width:761px) {
  .claims-list td,.claims-list th {padding:12px 9px;font-size:14px}
  .claims-list td:is(:nth-child(2),:nth-child(3)),.history-list td {min-width:92px;max-width:185px}
  .claims-list .wrap-note {min-width:94px;max-width:184px}
  .waiting-list td:nth-child(3) {min-width:190px}
  .claims-list td.row-actions,.claims-list th:last-child {position:sticky;right:0;box-shadow:-1px 0 0 #e2ecfb}
  .claims-list td.row-actions {background:white}
}
@media(max-width:1200px) {
  .progress-cards .panel {padding:14px;grid-template-columns:1fr;gap:3px}
}
@media(max-width:760px) {
  .progress-cards {grid-template-columns:1fr 1fr;gap:8px;margin-bottom:10px}
  .progress-cards .panel {padding:12px 14px;font-size:13px}
  .progress-cards b {font-size:22px}
  .progress-cards small {font-size:12px}
  .waiting-list td:nth-child(3) {grid-column:1/3}
  .waiting-list td.row-actions {grid-column:2/4;justify-content:flex-end}
  .history-list td:first-child {grid-column:span 2}
  nav {justify-content:space-around;gap:8px;margin-bottom:15px}
  nav button {font-size:14px;padding-bottom:8px}
  .claim-register .actions {flex-wrap:wrap}
  .claim-register .actions .el-button {margin:0;padding:8px 10px}
}
</style>
