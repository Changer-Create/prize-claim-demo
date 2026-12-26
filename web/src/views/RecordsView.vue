<script setup>
import { computed,inject,onMounted,nextTick,reactive,ref } from 'vue'
import {checkIncoming} from '../reconciliation.js'
import { useRoute,useRouter } from 'vue-router'
import { api,report } from '../api/client.js'
import { exportBook,readBook,winnerColumns } from '../api/excel.js'
import { when } from '../domain.js'
import {useRosterPage} from '../api/useRosterPage.js'
import { departmentLabel } from '../department.js'
import RosterPager from '../components/RosterPager.vue'
import ClaimAdjustment from './ClaimAdjustment.vue'
import DepartmentEditor from './DepartmentEditor.vue'
import AllocationDialog from './AllocationDialog.vue'
const props=defineProps({mode:String})
const {selected,loadActivities}=inject('events')
const router=useRouter()
const event=computed(()=>selected.value)
const base='/activities/'+event.value?.id
const winners=props.mode==='winners'
const stocks=ref([]),stock=ref([]),departmentRows=ref([]),busy=ref(false),dialog=ref(false),form=reactive({}),editing=ref()
const keyword=ref(String(useRoute().query.employee||'')),status=ref(''),picker=ref()
const title={winners:'中奖名单',stocks:'活动预留'}[props.mode]
const adjustment=ref()
const showWaiting=()=>router.push({path:'/admin/claims',query:{view:'waiting'}})
const deptFilter=ref(''),missingOnly=ref(false)
const filters=computed(()=>({view:'winners',keyword:keyword.value.trim(),status:status.value,
  department:deptFilter.value,missingOnly:missingOnly.value}))
const {size,page,go,anchor,load:refresh,loading,failed:readFailed,saving,result,summary:quantities,rows,total,departments,exportRows}
  =useRosterPage(base,filters,winners && !!event.value)
const waitingCount=computed(()=>winners?quantities.value.waiting_people:event.value?.waiting_people)
const canAdjust=computed(()=>['ACTIVE','ENDED'].includes(event.value?.status) && !busy.value && !loading.value)

const choices=computed(()=>stock.value.filter(i=>i.active && i.for_prize))
const allocator=ref(),pendingImport=ref(false),departmentEditor=ref()
const needsDepartment=computed(()=>quantities.value.missing_people)
function filterMissing(){
  missingOnly.value=!missingOnly.value
  deptFilter.value=keyword.value=status.value=''
  page.value=1
}
function suggestDepartment(q,done){
  done(departments.value.filter(d=>d.toLowerCase().includes(q.trim().toLowerCase())).slice(0,40).map(value=>({value})))
}
const groups=computed(()=>result.value?.groups||[])
const pendingTotal=computed(()=>quantities.value.pending)
const stateLabel=r=>({CLAIMED:'已领取',WAITING:'待领取',PENDING:'待分配'})[r.status] || '—'
function togglePending(){
  status.value=status.value==='PENDING'?'':'PENDING'
  keyword.value=deptFilter.value=''
  missingOnly.value=false
  page.value=1
}
const filtered=computed(()=>stocks.value.filter(r=>r.prize_name.toLowerCase().includes(keyword.value.trim().toLowerCase())))
const resultTotal=computed(()=>winners?
  (result.value?.people||0)+' 人 · '+(result.value?.quantity||0)+' 件 · '+total.value+' 条':filtered.value.length+' 种')
const isEnded=computed(()=>event.value?.status==='ENDED')
const canEdit=computed(()=>event.value && !readFailed.value && !isEnded.value && !busy.value && !loading.value)
async function load(){
  if(!event.value) return
  if(winners) return refresh()
  loading.value=true
  readFailed.value=false
  try{
    stocks.value=(await api.get(base+'/stocks')).data
    page.value=1
  } catch(e){
    readFailed.value=true;stocks.value=[];report(e)
  } finally{loading.value=false}
}
// Only bulk actions need a complete roster. A single department change or
// allocation fetches every affected row, independent of the visible page.
async function scopeRows(extra={}){
  return (await api.post(base+'/roster-export',{view:'winners',...extra})).data.rows
}
async function prepare(action){
  if(!canEdit.value) return
  busy.value=true
  try{await action()}catch(e){report(e)}finally{busy.value=false}
}
async function fetchStock(){
  stock.value=(await api.get('/inventory/overview')).data.items.filter(i=>!i.private_owner_id)
}
function editDepartment(row){
  return prepare(async()=>{
    departmentRows.value=await scopeRows(row?{employeeNo:row.employee_no}:{})
    await nextTick()
    departmentEditor.value?.open(row)
  })
}
function allocate(row,group){
  return prepare(async()=>{
    const [items]=await Promise.all([row?[row]:scopeRows({status:'PENDING',pendingPrize:group.name}),fetchStock()])
    if(group && (items.length!==group.records || items.reduce((n,r)=>n+r.quantity,0)!==group.quantity)){
      await load()
      throw new Error('待分配数量已变动，请重新核对')
    }
    await nextTick()
    allocator.value?.open(items)
  })
}
async function updated(){
  await Promise.all([load(),loadActivities()])
  if(readFailed.value) return
  if(!pendingTotal.value && status.value==='PENDING') status.value=''
  if(!needsDepartment.value) missingOnly.value=false
  if(!departments.value.includes(deptFilter.value)) deptFilter.value=''
}
function open(row){return prepare(async()=>{
  await fetchStock()
  editing.value=row?.id
  Object.assign(form,{employeeName:row?.employee_name||'',employeeNo:row?.employee_no||'',department:row?.department||'',
    prizeName:row?.prize_name||'',quantity:row?.quantity||1,revision:row?.claim_revision})
  dialog.value=true
})}
async function save(){
  if(busy.value) return
  if(!form.employeeName.trim() || !form.employeeNo.trim() || !form.prizeName) return ElMessage.warning('请填写完整中奖信息')
  if(!Number.isSafeInteger(form.quantity) || form.quantity<1 || form.quantity>99999999) return ElMessage.warning('数量须为 1 到 99999999 之间的整数')
  busy.value=true
  try{
    checkIncoming((await scopeRows({employeeNo:form.employeeNo.trim()})).filter(r=>r.status==='PENDING'||r.id!==editing.value),[form])
    if(editing.value) await api.put(base+'/records/'+editing.value,form)
    else await api.post(base+'/records',form)
    dialog.value=false
    ElMessage.success('已保存并更新活动预留')
    await updated()
  } catch(e){report(e)} finally{busy.value=false}
}
async function remove(row){
  if(!canEdit.value) return
  busy.value=true
  try{
    const pending=row.status==='PENDING'
    const action=pending?'待分配记录？':'记录并释放对应预留？'
    await ElMessageBox.confirm('删除 '+row.employee_name+' 的“'+row.prize_name+'”'+action,'删除记录',{type:'warning'})
    await api.post(base+(pending?'/pending/':'/records/')+row.id+'/remove',
      pending?row:{revision:row.claim_revision})
    ElMessage.success(pending?'已删除待分配记录':'已删除并释放预留')
    await updated()
  }catch(e){
    if(e==='cancel'||e==='close') return
    report(e)
    await updated()
  }finally{busy.value=false}
}
function selectFile(pending){
  pendingImport.value=pending
  picker.value.accept=pending?'.xlsx':'.xlsx,.xls'
  picker.value.click()
}
async function importList(e) {
  const file=e.target.files?.[0]
  if(!file) return
  e.target.value=''
  busy.value=true
  try{
    if(pendingImport.value && !file.name.toLowerCase().endsWith('.xlsx')) throw new Error('待分配名单请使用 .xlsx 模板')
    let data
    const legacy=file.name.toLowerCase().endsWith('.xls')
    if(legacy){
      const formData=new FormData();formData.append('file',file)
      data=(await api.post(base+'/import-preview',formData)).data
    }else{
      const sheet=await readBook(file,['姓名','工号','奖品名称','数量'],10000)
      data=sheet.map(x=>({employeeName:x['姓名'],employeeNo:x['工号'],department:x[departmentLabel]||'',prizeName:x['奖品名称'],quantity:x['数量'],line:x.sourceLine}))
    }
    const count=new Map()
    data.forEach((row,n)=>{
      if([...row.department].length>120) throw new Error('第 '+(row.line||n+2)+' 行的部门不能超过 120 个字')
      if(!row.employeeName || !row.employeeNo || !row.prizeName || !/^[1-9][0-9]{0,7}$/.test(row.quantity)) throw new Error('第 '+(row.line||n+2)+' 行缺少姓名、工号、奖品或正整数数量')
      count.set(row.prizeName,(count.get(row.prizeName)||0)+Number(row.quantity))
    })
    const existing=await scopeRows()
    const warnings=checkIncoming(existing,data)
    if(warnings.length || legacy){
      const message=warnings.slice(0,5).map(r=>r.no+' '+r.name+' · '+r.issue).join('；')
      await ElMessageBox.confirm((legacy?'旧版表格仅识别“部门”表头，请核对部门信息。':'')+
        (warnings.length?'共 '+warnings.length+' 项提醒。'+message:''),'名单一致性检查',{type:'warning'})
    }
    if(pendingImport.value){
      const qty=[...count.values()].reduce((s,n)=>s+n,0)
      await ElMessageBox.confirm('共 '+data.length+' 条、'+qty+' 份。按表格顺序保留奖品名称，分配前不会预留库存或生成领取码。','导入待分配名单',{confirmButtonText:'确认暂存',cancelButtonText:'取消'})
      await api.post(base+'/pending',{rows:data.map(x=>({employee_no:x.employeeNo,employee_name:x.employeeName,
        department:x.department,prize_name:x.prizeName,quantity:x.quantity}))})
      ElMessage.success('已加入待分配名单，未预留库存')
      await updated()
      return
    }
    await fetchStock()
    const summary=[...count].map(([name,q])=>{
      const item=choices.value.find(i=>i.name===name)
      if(!item) throw new Error('“'+name+'”未建档或未开启可作奖品')
      if(q>item.available) throw new Error('“'+name+'”需要 '+q+'，当前仅可用 '+item.available)
      return name+' × '+q
    })
    await ElMessageBox.confirm('即将导入 '+data.length+' 条中奖记录并预留 '+count.size+' 种物品。'+summary.slice(0,10).join('、')+(summary.length>10?' 等。':'。'),'核对预留',{confirmButtonText:'确认导入'})
    await api.post(base+'/import',{rows:data.map(({line,...r})=>r)})
    ElMessage.success('已导入并预留')
    await updated()
  } catch(e){report(e)} finally{busy.value=false}
}
function template(){
  exportBook('中奖名单模板',winnerColumns,[['示例员工','001001','示例部门','请填写物品名称',1]]).catch(report)
}
function exportList(){
  return exportRows(list=>{
    const data=list.map(r=>[r.employee_name,r.employee_no,r.department,r.prize_name,r.quantity,stateLabel(r),when(r.claimed_time),r.conflict?'工号冲突，待核对':''])
    return exportBook(title+'-'+event.value.name,[...winnerColumns,'领取状态','领取时间','名单检查'],data)
  })
}
if(!winners) onMounted(load)
</script>
<template>
  <section>
    <div class="page-heading">
      <h1>{{title}}</h1>
      <div v-if="event" class="actions">
        <template v-if="mode==='winners'">
          <el-button @click="template">下载模板</el-button>
          <el-button :disabled="!canEdit || !(quantities.waiting || quantities.pending)" @click="editDepartment()">批量更新部门</el-button>
          <el-button :disabled="!canEdit" :loading="busy" @click="selectFile(false)">导入 Excel</el-button>
          <el-button :disabled="!canEdit" @click="selectFile(true)">导入待分配</el-button>
          <input hidden ref="picker" type="file" accept=".xlsx,.xls" @change="importList"/>
        </template>
        <el-button v-if="mode!=='stocks'" :disabled="loading || !total" :loading="saving" @click="exportList">导出 Excel</el-button>
        <el-button v-if="mode==='winners'" :disabled="!canEdit" type="primary" @click="open()">新增中奖记录</el-button>
        <el-button v-if="mode==='stocks'" type="primary" @click="router.push('/admin/inventory')">查看物品库存</el-button>
      </div>
    </div>
    <div v-if="!event" class="panel no-results"><p>请先创建并选择活动</p><router-link to="/admin/activities">前往活动管理</router-link></div>
    <div v-else class="panel content-panel">
      <template v-if="winners && quantities.people">
        <p v-if="quantities.alerts" role="status">名单检查有 {{quantities.alerts}} 项提醒，涉及 {{quantities.conflicts}} 个姓名冲突工号。
          <router-link to="/admin/reconciliation">核对明细</router-link></p>
        <div class="prize-totals">
          <span>中奖 <b>{{quantities.people}}</b> 人</span><span>共 <b>{{quantities.total}}</b> 份</span>
          <button class="remaining" type="button" @click="showWaiting">未领 <b>{{waitingCount}}</b> 人 · <b>{{quantities.waiting}}</b> 件　查看名单</button>
          <span>已领取 <b>{{quantities.claimed}}</b> 份</span>
          <button v-if="needsDepartment" type="button" :aria-pressed="missingOnly" @click="filterMissing">
            缺部门 <b>{{needsDepartment}}</b> 人 · {{missingOnly?'显示全部':'查看'}}
          </button>
          <button v-if="pendingTotal" type="button" :aria-pressed="status==='PENDING'" @click="togglePending">
            待分配 <b>{{pendingTotal}}</b> 份 · {{status==='PENDING'?'显示全部':'仅看待分配'}}
          </button>
        </div>
        <div v-if="groups.length" class="pending-block">
          <div v-for="g in groups" :key="g.name" class="pending-line">
            <div><b>{{g.name}}</b><span>{{g.records}} 人 · {{g.quantity}} 份</span></div>
            <el-button v-if="!isEnded" type="primary" plain :disabled="!canEdit" @click="allocate(null,g)">批量分配</el-button>
          </div>
          <p>待分配奖品仅管理员可见，不占用库存。批量分配包含本场同名奖品的全部待分配记录。</p>
        </div>
      </template>
      <div v-if="mode==='stocks'" class="prize-totals">
        <button type="button" class="remaining" @click="showWaiting">未领 <b>{{waitingCount}}</b> 人 · <b>{{event.waiting_quantity}}</b> 件　查看名单</button>
      </div>
      <div ref="anchor" class="filters" style="scroll-margin-top:84px">
        <el-input clearable v-model="keyword" maxlength="300" :placeholder="mode==='stocks'?'搜索物品名称':'搜索姓名、工号、部门或奖品'" @input="!winners && (page=1)"/>
        <el-select v-if="mode!=='stocks'" v-model="deptFilter" filterable clearable placeholder="全部部门"
          aria-label="按部门筛选" class="department-select" @change="missingOnly=false">
          <el-option v-for="d in departments" :key="d" :value="d" :label="d"/>
        </el-select>
        <el-select v-if="mode!=='stocks'" v-model="status" clearable placeholder="全部">
          <el-option label="待分配" value="PENDING"/><el-option label="待领取" value="WAITING"/><el-option label="已领取" value="CLAIMED"/>
        </el-select>
        <span>{{loading?'正在查询…':'共 '+resultTotal}}</span>
      </div>
      <RosterPager v-if="total>size" :page="page" :size="size" :total="total" :loading="loading" @go="go"/>
      <el-alert v-if="isEnded" :closable="false" type="info" title="活动已结束，未领取物品已释放预留。"/>
      <p v-else-if="mode==='winners' && !groups.length" class="hint">正式名单自动预留，核销时扣减实存。款式未定可先导入待分配。修改正式记录后请重新生成领取码。</p>
      <div v-loading="loading" class="table-wrap">
        <table v-if="mode==='stocks'" class="simple-table mobile-rows reserve-list">
          <thead><tr><th>奖品名称</th><th>名单数量</th><th>已领取</th><th>未领取</th><th>本场预留</th><th>全部实存</th><th>目前可用</th></tr></thead>
          <tbody><tr v-for="r in filtered.slice((page-1)*size,page*size)" :key="r.id">
            <td><b>{{r.prize_name}}</b></td><td data-label="名单数量">{{r.total_quantity}}</td>
            <td data-label="已领取">{{r.claimed_quantity}}</td><td data-label="未领取">{{r.remaining_quantity}}</td><td data-label="本场预留">{{r.reserved_here}}</td><td data-label="全部实存">{{r.on_hand}}</td><td data-label="可用">{{r.available}}</td>
          </tr></tbody>
        </table>
        <table v-else :class="['simple-table','mobile-rows',mode+'-list']">
          <thead><tr><th>姓名 / 工号</th><th>{{departmentLabel}}</th><th>奖品</th><th>数量</th>
            <th>状态</th><th>操作</th>
          </tr></thead>
          <tbody><tr v-for="r in rows" :key="r.status+'-'+r.id">
            <td><b>{{r.employee_name}}</b><small>{{r.employee_no}}</small></td><td data-label="部门 / 公司" class="department-cell">
              <button v-if="mode==='winners' && r.status!=='CLAIMED' && canEdit" type="button" class="name-link"
                :aria-label="'修改'+r.employee_name+'的部门'" @click="editDepartment(r)">{{r.department||'填写部门'}}</button>
              <span v-else>{{r.department||'—'}}</span>
            </td><td data-label="奖品">{{r.prize_name}}</td><td data-label="数量">{{r.quantity}}</td>
            <td><span class="chip" :class="r.status==='CLAIMED'?'plus':r.status==='PENDING'?'hold':'reserved'">{{stateLabel(r)}}</span></td>
            <td class="row-actions">
              <router-link v-if="r.conflict" to="/admin/reconciliation">工号冲突</router-link>
              <button v-else-if="r.status==='WAITING' && canAdjust" @click="adjustment.open([r])">手动核销</button>
              <template v-if="r.status!=='CLAIMED' && canEdit">
                <button v-if="r.status==='PENDING'" @click="allocate(r)">分配库存</button>
                <button v-else @click="open(r)">编辑</button>
                <button class="danger" @click="remove(r)">删除</button>
              </template>
              <template v-else-if="r.status==='CLAIMED' && canAdjust">
                <button v-if="r.can_undo" class="danger" @click="adjustment.open([r])">撤销核销</button>
                <span v-else>无出库流水</span>
              </template>
              <span v-else-if="!canAdjust || r.status!=='WAITING'">—</span>
            </td>
          </tr></tbody>
        </table>
      </div>
      <p v-if="readFailed" class="no-results" role="alert">名单读取失败，请重新核对。<el-button @click="load">重新加载</el-button></p>
      <p v-else-if="!(winners?total:filtered.length) && !loading" class="no-results">本活动暂无符合条件的记录</p>
      <el-pagination v-if="winners && total>size" :current-page="page" @update:current-page="go" :total="total" :page-size="size" :pager-count="5" layout="prev,pager,next"/>
      <el-pagination v-else-if="!winners && filtered.length>size" v-model:current-page="page" :total="filtered.length" :page-size="size" layout="prev,pager,next"/>
    </div>
    <ClaimAdjustment v-if="mode==='winners' && event" ref="adjustment" :event="event" @updated="updated"/>
    <DepartmentEditor v-if="mode==='winners' && event" ref="departmentEditor" :base="base" :rows="departmentRows" @saved="updated"/>
    <AllocationDialog v-if="mode==='winners'" ref="allocator" :base="base" :items="stock" @saved="updated"/>
    <el-dialog v-model="dialog" width="520px" :title="editing?'编辑中奖记录':'新增中奖记录'" :close-on-click-modal="false">
      <el-form label-position="top">
        <div class="form-row">
          <el-form-item label="员工姓名" required><el-input v-model="form.employeeName" maxlength="100"/></el-form-item>
          <el-form-item label="员工工号" required><el-input v-model="form.employeeNo" maxlength="80"/></el-form-item>
        </div>
        <el-form-item :label="departmentLabel"><el-autocomplete v-model="form.department" :fetch-suggestions="suggestDepartment"
          placeholder="集团填一级部门，其他组织填旗下公司名称" maxlength="120" style="width:100%" clearable/></el-form-item>
        <el-form-item label="奖品" required><el-select v-model="form.prizeName" filterable placeholder="选择已建档的奖品">
          <el-option v-for="i in choices" :key="i.id" :label="i.name+' · 可用 '+i.available" :value="i.name"/>
        </el-select></el-form-item>
        <p v-if="!choices.length" class="hint">请先在物品库存中增加物品并开启“可作奖品”。</p>
        <el-form-item label="数量" required><el-input-number v-model="form.quantity" inputmode="numeric"/></el-form-item>
      </el-form>
      <template #footer><el-button @click="dialog=false">取消</el-button><el-button type="primary" :loading="busy" @click="save">保存并预留</el-button></template>
    </el-dialog>
  </section>
</template>
<style scoped>
.department-cell,.department-cell .name-link {white-space:normal;overflow-wrap:anywhere;line-height:1.6;text-align:left}
.department-cell .name-link {font-size:14px;color:var(--primary);min-height:28px}
.department-cell .name-link:hover {text-decoration:underline}
.filters>.department-select.el-select {width:210px;max-width:100%}
.prize-totals button+button {margin-left:0}
@media(min-width:761px) {.simple-table .department-cell {min-width:120px;max-width:210px}}
.prize-totals {display:flex;gap:10px 22px;align-items:center;flex-wrap:wrap;margin:0 0 18px;font-size:14px;color:#445a7f}
.prize-totals b {color:var(--navy);font-size:18px;margin:0 3px}
.prize-totals button {margin-left:auto;background:#fff4dc;color:#87500e;border-radius:10px;padding:5px 12px}
.prize-totals button b {color:inherit}
.prize-totals button:hover,.prize-totals button[aria-pressed=true] {box-shadow:inset 0 0 0 1px #e7b759}
.prize-totals button.remaining {background:#e8f1ff;color:#1256d6;margin-left:0}
.prize-totals button.remaining:hover {box-shadow:inset 0 0 0 1px #9abaef}
@media(max-width:760px) {
  .winners-list td.row-actions {grid-column:2/-1;gap:6px 14px;justify-content:flex-end}
}
.pending-block {background:linear-gradient(105deg,#eff6ff,#f6fbff);border:1px solid #d6e7ff;border-radius:12px;padding:13px 16px;margin-bottom:18px}
.pending-line {display:flex;align-items:center;justify-content:space-between;gap:10px}
.pending-line+.pending-line {border-top:1px solid #dae6fa;padding-top:10px;margin-top:10px}
.pending-line>div {display:flex;align-items:baseline;gap:3px 16px;flex-wrap:wrap;overflow-wrap:anywhere}
.pending-line b {color:#10459e}
.pending-line span {color:#355786;font-size:14px}
.pending-block p {margin-top:6px;color:#516989;font-size:13px}
.chip.reserved {background:#ecf4ff;color:#165ac8}
@media(max-width:620px) {
  .prize-totals {display:grid;grid-template-columns:1fr 1fr;gap:8px}
  .prize-totals button {grid-column:1/-1;margin:2px 0 0}
  .pending-block {padding:12px}
  .pending-line .el-button {flex-shrink:0}
}
</style>
