<script setup>
import { computed, ref, watch, nextTick, onMounted } from 'vue'
import { useRouter } from 'vue-router'
import { ArrowLeft, OfficeBuilding, Search, Refresh, CircleCheckFilled } from '@element-plus/icons-vue'
import { api, errorMessage } from '../api/client.js'
import { isQueryConnectionError, reportPrizeQuery } from '../api/prizeQuery.js'
import { selectionBody } from '../department.js'
import { ticketRoute } from '../claimReturn.js'
import PrizeSummary from '../components/PrizeSummary.vue'

const props=defineProps({person:{type:Object,required:true},options:{type:Array,required:true},resume:Boolean})
const emit=defineEmits(['close'])
const router=useRouter()
const activity=ref(props.options.length===1 ? props.options[0].activityToken : '')
const option=computed(()=>props.options.find(o=>o.activityToken===activity.value))
const input=ref(''),department=ref(''),loaded=ref(false),loading=ref(false),issuing=ref(false)
const people=ref([]),checked=ref(new Set()),keyword=ref(''),review=ref(false),failure=ref('')
const outdated=ref(false)
let sequence=0
onMounted(()=>{
  if(props.resume && option.value) load(option.value.department)
})
const visible=computed(()=>{
  const term=keyword.value.trim().toLowerCase()
  return people.value.filter(p=>!term || p.name.toLowerCase().includes(term) || p.numberHint.includes(term))
})
const chosen=computed(()=>people.value.map(p=>({...p,records:p.records.filter(r=>checked.value.has(r.id))})).filter(p=>p.records.length))
const records=computed(()=>chosen.value.flatMap(p=>p.records))
const shown=computed(()=>visible.value.flatMap(p=>p.records))
const quantity=computed(()=>records.value.reduce((sum,row)=>sum+row.quantity,0))
const owner=computed(()=>chosen.value.some(p=>p.isSelf))
const selected=rows=>rows.length>0 && rows.every(r=>checked.value.has(r.id))
const partial=rows=>!selected(rows) && rows.some(r=>checked.value.has(r.id))
function toggle(rows,yes){
  if(issuing.value) return
  for(const r of rows) yes?checked.value.add(r.id):checked.value.delete(r.id)
}
function top(){nextTick(()=>window.scrollTo({top:0,behavior:'instant'}))}
function reset(){
  sequence++
  input.value=department.value=keyword.value=failure.value=''
  people.value=[]
  checked.value.clear()
  loaded.value=loading.value=review.value=false
}
watch(activity,reset)
function suggest(text,done){
  const name=option.value?.department
  done(name && name.toLowerCase().includes(text.trim().toLowerCase()) ? [{value:name}] : [])
}
async function load(name){
  if(!name || option.value?.department!==name || issuing.value || loading.value) return
  const version=++sequence
  outdated.value=false
  department.value=name
  failure.value=keyword.value=''
  checked.value.clear()
  loaded.value=review.value=false
  people.value=[]
  loading.value=true
  try{
    const {data}=await api.post('/public/department-list',{
      activityToken:activity.value,department:name,receiverName:props.person.employeeName,receiverEmployeeNo:props.person.employeeNo
    })
    if(version!==sequence) return
    people.value=data.people
    loaded.value=true
  } catch(e) {
    if(version!==sequence) return
    const disconnected=isQueryConnectionError(e)
    failure.value=disconnected?'网络连接失败，请恢复网络后重试。':errorMessage(e)
    if(disconnected) await reportPrizeQuery(e)
  }
  finally{ if(version===sequence) loading.value=false }
}
function back(){
  if(issuing.value) return
  if(review.value) review.value=false
  else {sequence++; emit('close')}
  top()
}
async function issue(){
  if(issuing.value || !review.value || !records.value.length || failure.value) return
  issuing.value=true
  try {
    const {data}=await api.post('/public/department-batches',selectionBody(props.person,option.value,records.value))
    await router.push(ticketRoute('/batch/'+data.batchToken,props.person,activity.value,{department:true}))
  } catch(e) {
    outdated.value=e.response?.status===409
    failure.value=errorMessage(e)
    review.value=false
    loaded.value=false
    people.value=[]
    checked.value.clear()
    top()
  } finally {issuing.value=false}
}
</script>
<template>
  <section class="pickup-flow">
    <button class="pickup-back" type="button" @click="back" :disabled="issuing"><ArrowLeft/>{{review?'返回修改':'返回领奖'}}</button>
    <header class="pickup-title">
      <div>
        <h1>{{review?'核对领取清单':'一键代领'}}</h1>
        <p>领取人 · {{person.employeeName}}<span v-if="option"> · {{option.activityName}}</span></p>
      </div>
      <img src="/stickers/stock.webp" width="76" height="76" alt=""/>
    </header>
    <template v-if="!review">
      <div class="pick-field">
        <template v-if="options.length>1">
          <label for="pick-event">选择活动</label>
          <el-select id="pick-event" size="large" v-model="activity" placeholder="请选择一场活动">
            <el-option v-for="o in options" :key="o.activityToken" :value="o.activityToken" :label="o.activityName"/>
          </el-select>
        </template>
        <template v-if="option">
          <template v-if="!department">
            <label for="pick-dept">我的部门（旗下公司）</label>
            <el-autocomplete v-model="input" id="pick-dept" :fetch-suggestions="suggest" size="large" :prefix-icon="OfficeBuilding"
              placeholder="输入部门或公司关键词" clearable :debounce="0" :trigger-on-focus="true" highlight-first-item
              autocomplete="off" popper-class="department-options" @select="item=>load(item.value)"/>
            <p v-if="input && !option.department.toLowerCase().includes(input.trim().toLowerCase())" class="mismatch">没有匹配的部门，请核对关键词或联系管理员。</p>
            <p v-else>从联想结果中选择，只显示你在本场登记的部门。</p>
          </template>
          <div v-else class="dept-selected"><OfficeBuilding/><b>{{department}}</b><button type="button" @click="reset">重选</button></div>
        </template>
      </div>
      <div v-if="failure" class="pick-field" role="alert">
        {{failure}}<el-button class="full-action" @click="load(department)">{{outdated?'重新选择奖品':'重新加载待领清单'}}</el-button>
      </div>
      <div v-else-if="loading" class="no-results" role="status">正在查询本部门待领奖品…</div>
      <template v-else-if="loaded">
        <div class="pick-tools">
          <h3>本部门待领 · {{people.length}} 人</h3>
          <button type="button" @click="load(department)" :disabled="loading"><Refresh/>刷新</button>
        </div>
        <div v-if="!people.length" class="no-results">
          <img class="mascot" src="/stickers/check.webp" width="98" height="98" alt=""/>
          本部门暂无可领取的奖品
        </div>
        <template v-else>
          <el-input v-if="people.length>12" v-model="keyword" :prefix-icon="Search" placeholder="搜索姓名或工号尾号" clearable size="large"/>
          <div v-if="people.length>1" class="pick-tools">
            <label><input type="checkbox" :checked="selected(shown)" :indeterminate="partial(shown)" :disabled="!shown.length"
              @change="toggle(shown,$event.target.checked)"/>{{keyword?'全选搜索结果':'全选本部门'}}</label>
            <button v-if="records.length && keyword" type="button" @click="checked.clear()">清空选择</button>
          </div>
          <p v-if="!visible.length" class="no-results">没有匹配的待领人员</p>
          <section v-for="p in visible" :key="p.key" class="pick-person" :class="{picked:partial(p.records)||selected(p.records)}">
            <label class="person-heading" :class="{'one-prize':p.records.length===1}">
              <input type="checkbox" :checked="selected(p.records)" :indeterminate="partial(p.records)" @change="toggle(p.records,$event.target.checked)"/>
              <span class="person-info"><b>{{p.name}}</b><small>{{p.numberHint}}</small><span v-if="p.isSelf">本人</span>
                <span v-if="p.records.length===1" class="one-line">{{p.records[0].prize_name}}</span>
              </span>
              <strong v-if="p.records.length===1">× {{p.records[0].quantity}} {{p.records[0].unit}}</strong>
            </label>
            <template v-if="p.records.length>1">
              <label v-for="r in p.records" :key="r.id" class="pick-line">
                <input type="checkbox" :checked="checked.has(r.id)" @change="toggle([r],$event.target.checked)"/>
                <span>{{r.prize_name}}</span><b>× {{r.quantity}} {{r.unit}}</b>
              </label>
            </template>
          </section>
          <p class="pick-tip">勾选姓名可选中此人的全部待领奖品。</p>
          <div class="pick-footer">
            <div aria-live="polite"><b>已选 {{chosen.length}} 人 · {{quantity}} 件</b>
              <span v-if="records.length>1000">单次最多 1000 条，请分批选择</span>
              <span v-else>{{records.length}} 条奖品记录</span>
            </div>
            <el-button type="primary" size="large" :disabled="!records.length || records.length>1000" @click="review=true;top()">核对清单</el-button>
          </div>
        </template>
      </template>
    </template>
    <template v-else>
      <div class="pickup-review">
        <CircleCheckFilled/>
        <div><strong>{{department}}</strong>
          <p>共 {{chosen.length}} 人 · {{records.length}} 条 · {{quantity}} 件{{owner?'（含本人）':''}}</p>
        </div>
      </div>
      <PrizeSummary :records="records"/>
      <h3>按人核对</h3>
      <section v-for="p in chosen" :key="p.key" class="pick-person">
        <div class="person-heading"><b>{{p.name}}</b><small>{{p.numberHint}}</small><span v-if="p.isSelf">本人</span></div>
        <div v-for="r in p.records" :key="r.id" class="pick-line"><span>{{r.prize_name}}</span><b>× {{r.quantity}} {{r.unit}}</b></div>
      </section>
      <p class="pick-tip">请确认已取得同事同意。出示一个领取码，工作人员扫码确认后统一核销。</p>
      <div class="pick-footer"><el-button type="primary" size="large" :loading="issuing" @click="issue">生成统一领取二维码</el-button></div>
    </template>
  </section>
</template>
<style scoped>
.pickup-flow {padding-bottom:12px}
.pickup-flow button:not(.el-button) {display:inline-flex;align-items:center;gap:4px;padding:6px 0;color:var(--primary);font:inherit;font-size:14px;background:none;border:0;cursor:pointer}
.pickup-flow button:not(.el-button):disabled {color:#8c9bb2;cursor:default}
.pickup-flow button svg {width:16px}
.pickup-title,.pick-tools,.person-heading,.pick-line,.dept-selected,.pick-footer,.pickup-review {display:flex;align-items:center;gap:10px;justify-content:space-between}
.pickup-title {margin:10px 0 18px}
.pickup-title img {flex:none;object-fit:contain}
.pickup-title h1 {font-size:26px;margin:0 0 6px}
.pickup-title p,.pick-field p,.pick-tip,.pickup-review p {color:var(--muted);line-height:1.6;margin:0;font-size:14px}
.pick-field,.pick-person,.pick-footer {padding:17px 18px;border-radius:16px;border:1px solid #dde9fa;background:white;margin:10px 0}
.pick-field label {display:block;margin:15px 0 8px;font-size:14px;font-weight:650}
.pick-field label:first-child {margin-top:0}
.pick-field .el-autocomplete {width:100%}
.pick-field .el-select+.dept-selected {margin-top:14px}
.pick-field :deep(.el-select__placeholder) {max-width:100%}
.pick-person {scroll-margin-bottom:100px}
.pick-line {scroll-margin-bottom:100px}
.pick-field p {margin-top:10px;font-size:13px}
.pick-field .mismatch,.pick-field[role=alert] {color:var(--error)}
.dept-selected,.pickup-review {justify-content:flex-start}
.dept-selected svg,.pickup-review svg {width:24px;flex:none;color:var(--primary)}
.dept-selected button {flex:none;margin-left:auto}
.pick-tools {flex-wrap:wrap;margin:12px 0 8px;font-size:14px}
.pick-tools h3 {margin:0}
.pick-tools label,.person-heading,.pick-line {display:flex;gap:9px;align-items:center;justify-content:flex-start}
.pickup-flow input[type=checkbox] {width:19px;height:19px;flex:none;margin:0;accent-color:var(--primary);cursor:pointer}
.pickup-flow label:not(.pick-field label) {cursor:pointer}
.pick-person {padding:10px 16px 8px}
.pick-person.picked {border-color:#669cff;box-shadow:0 2px 9px #2372f511}
.person-heading {min-height:40px;flex-wrap:wrap;padding:4px 0 9px}
.person-info {flex:1;min-width:0;display:flex;align-items:center;gap:5px 9px;flex-wrap:wrap}
.person-heading.one-prize {padding:4px 0 6px}
.person-heading strong {font-size:14px;color:var(--primary);max-width:42%}
.one-line {width:100%;font-size:14px;color:#415673}
.person-heading small {color:var(--muted);font-size:13px}
.person-heading span:not(.person-info):not(.one-line) {background:var(--red-soft);color:var(--primary);font-size:12px;padding:2px 8px;border-radius:6px}
.pick-line {padding:11px 0;min-height:44px;border-top:1px solid var(--line);font-size:14px}
.pick-line b {margin-left:auto;color:var(--primary);max-width:48%;flex-shrink:0}
.pick-line span {flex:1}
.pick-tip {font-size:13px;margin:12px 2px}
.pick-footer {position:sticky;bottom:0;z-index:4;box-shadow:0 -5px 24px #1548a413;margin:12px 0 0;padding:13px 15px calc(13px + env(safe-area-inset-bottom))}
.pick-footer b {font-size:15px}
.pick-footer span {display:block;margin-top:3px;color:var(--muted);font-size:12px}
.pick-footer .el-button:only-child {width:100%}
.pickup-review {background:#e1eeff;border-radius:14px;padding:16px;gap:14px}
.pickup-review p {margin-top:4px}
@media(max-width:365px){.pick-footer .el-button {padding:10px}.pick-footer {padding-left:10px;padding-right:10px}.pick-person {padding:9px 12px 6px}}
</style>
<style>
.department-options .el-autocomplete-suggestion li {line-height:1.5;white-space:normal;overflow-wrap:anywhere;padding:12px 16px}
</style>
