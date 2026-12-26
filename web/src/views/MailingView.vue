<script setup>
import { computed, nextTick, onMounted, onBeforeUnmount, ref } from 'vue'
import { CopyDocument, Download, Plus, Refresh, Search, Upload } from '@element-plus/icons-vue'
import { api, errorMessage, report } from '../api/client.js'
import { when } from '../domain.js'
import { jdShippingText, shippingAddress } from '../mailing.js'
import { mailWorkbook,readMailRoster } from '../api/mailingBooks.js'
import RosterPager from '../components/RosterPager.vue'
import MailShare from '../components/MailShare.vue'

const batches=ref([]), selected=ref(null), loading=ref(true), busy=ref(false), error=ref('')
const batch=computed(()=>batches.value.find(b=>b.id===selected.value))
const status=ref(''),keyword=ref(''),page=ref(1),total=ref(0),rows=ref([])
const creating=ref(false), name=ref(''), importing=ref(false), upload=ref(null), pending=ref(null)
const detail=ref(null), copyArea=ref(null), copying=ref(false)
const combined=computed(()=>detail.value?jdShippingText(detail.value):'')
const tools=ref(null)
let serial=0, searchTimer, controller, disposed=false
function cancelSearch(){
  clearTimeout(searchTimer)
  controller?.abort()
  serial++
}
const apiRoot='/inventory/mailing/'
async function send(action,body={},id=selected.value){
  return (await api.post(apiRoot+action,{...body,batchId:id})).data
}
async function load(all=false,id=selected.value){
  if(disposed)return
  cancelSearch()
  const attempt=serial
  controller=new AbortController()
  const options={signal:controller.signal}
  loading.value=true
  error.value=''
  try{
    if(all){
      const list=(await api.get(apiRoot+'batches',options)).data
      if(attempt!==serial)return
      batches.value=list
      selected.value=list.some(b=>b.id===id)?id:list[0]?.id
    }
    if(!batch.value){rows.value=[];total.value=0;return}
    const {data:result}=await api.post(apiRoot+'list',{batchId:selected.value,keyword:keyword.value.trim(),status:status.value,page:page.value},options)
    if(attempt!==serial)return
    Object.assign(batch.value,{total:result.count,registered:result.registered,active:result.active,revision:result.revision})
    rows.value=result.items
    total.value=result.total
    page.value=result.page
  }catch(e){
    if(attempt===serial){error.value=errorMessage(e);rows.value=[]}
  }finally{if(attempt===serial)loading.value=false}
}
function search(){page.value=1;load()}
async function move(n){
  if(n===page.value||loading.value||busy.value)return
  page.value=n
  await load()
  await nextTick()
  if(!disposed && tools.value?.getBoundingClientRect().top<70) tools.value.scrollIntoView({block:'start'})
}
function reset(){
  keyword.value='';status.value='';page.value=1;rows.value=[];total.value=0
  detail.value=null;importing.value=false;pending.value=null
}
function change(id){reset();selected.value=id;load()}
function queueSearch(){
  cancelSearch()
  page.value=1
  loading.value=true
  if(!keyword.value.trim())return load()
  searchTimer=setTimeout(search,280)
}
onMounted(()=>load(true))
onBeforeUnmount(()=>{disposed=true;cancelSearch();detail.value=null;pending.value=null;rows.value=[]})
async function create(){
  if(busy.value||!name.value.trim())return
  busy.value=true
  try{
    const added=await send('create',{name:name.value.trim()},null)
    creating.value=false
    reset()
    await load(true,added.id)
    ElMessage.success('批次已建好，请导入登记名单')
  }catch(e){report(e)}
  finally{busy.value=false}
}
async function toggle(){
  if(busy.value||!batch.value)return
  const b=batch.value, active=b.active
  const title=active?'暂停登记':'重新开放'
  try{
    await ElMessageBox.confirm(active?'暂停后，本批链接暂时不能核验或提交。已登记地址仍可导出。':'本批原链接和二维码将恢复使用。如旧链接已外传，请在分享窗口重置。',title+'？',{
      confirmButtonText:title,cancelButtonText:'取消',type:'warning'
    })
    busy.value=true
    await send(active?'close':'open',{revision:b.revision},b.id)
    ElMessage.success(active?'已暂停登记':'已重新开放登记')
  }catch(e){if(e==='cancel'||e==='close')return;report(e)}
  finally{busy.value=false}
  await load(true)
}
function openImport(){
  pending.value=null
  importing.value=true
}
async function pick(e){
  const file=e.target.files?.[0]
  e.target.value=''
  if(!file)return
  busy.value=true
  pending.value=null
  try{pending.value=await readMailRoster(file)}
  catch(e){report(e)}
  finally{busy.value=false}
}
async function importRows(){
  if(busy.value||!pending.value?.rows?.length)return
  busy.value=true
  try{
    const result=await send('import',{rows:pending.value.rows})
    ElMessage.success('新增 '+result.added+' 人，已在名单中 '+result.existing+' 人')
    reset()
    await load(true)
  }catch(e){report(e)}
  finally{busy.value=false}
}
async function downloadTemplate(){
  try{await mailWorkbook(null,[])}catch(e){report(e)}
}
async function exportRows(){
  if(busy.value||!batch.value?.registered)return
  const b=batch.value
  try{
    await ElMessageBox.confirm('将导出「'+b.name+'」全部已登记人员，包含完整手机号和地址。请仅用于本次邮寄并妥善保管。','导出邮寄信息？',{
      confirmButtonText:'确认导出',cancelButtonText:'取消'
    })
    busy.value=true
    const records=await send('shipping-list',{},b.id)
    if(disposed)return
    if(!records.length){ElMessage.info('暂无已登记地址');return}
    await mailWorkbook(b.name,records)
    ElMessage.success('已导出 '+records.length+' 人，最后一列可直接复制到京东')
  }catch(e){report(e)}
  finally{busy.value=false}
}
const reference=r=>({memberId:r.id,revision:r.revision})
async function readDetail(row){
  if(busy.value)return
  const id=selected.value
  busy.value=true
  try{
    const result=await send('detail',reference(row),id)
    if(!disposed&&id===selected.value)detail.value={...row,...result}
  }catch(e){report(e);await load()}
  finally{busy.value=false}
}
async function copy(){
  if(!combined.value||copying.value)return
  copying.value=true
  try{
    await navigator.clipboard.writeText(combined.value)
    ElMessage.success('已复制收件信息，可粘贴到京东')
  }catch{
    copyArea.value?.focus()
    copyArea.value?.select()
    ElMessage.info('请长按或按 Ctrl+C 复制选中的文字')
  }finally{copying.value=false}
}
async function remove(row,returning=false){
  if(busy.value)return
  const title=returning?'退回重填':'移出名单'
  const id=selected.value
  try{
    await ElMessageBox.confirm(row.employee_name+'（'+row.employee_no+'）'+(returning?
      ' 的原收件信息将被清空。请通知本人重新扫码登记，已下载的地址表需重新导出。':' 将失去本批登记资格。'),title+'？',{
      confirmButtonText:title,cancelButtonText:'取消',type:'warning'
    })
    busy.value=true
    await send(returning?'return':'remove',reference(row),id)
    ElMessage.success(returning?'已退回，请通知员工重新登记':'已移出本批名单')
  }catch(e){if(e==='cancel'||e==='close')return;report(e)}
  finally{busy.value=false}
  detail.value=null
  await load()
}
</script>
<template>
  <div class="mail-admin">
    <div class="page-heading">
      <div><h1>邮寄登记</h1><p>按批次收集驻外员工的收件地址，独立于领奖和库存。</p></div>
      <div>
        <el-button :icon="Plus" :disabled="busy||loading" @click="name='';creating=true">新建批次</el-button>
        <MailShare v-if="batch" :key="batch.id" :batch="batch" @changed="load(true)"/>
      </div>
    </div>
    <section v-if="error" role="alert" class="panel empty-panel">{{error}} <el-button @click="load(true)">重新加载</el-button></section>
    <section v-else-if="!batch" class="panel empty-panel">
      <span v-if="loading">正在读取登记批次…</span>
      <template v-else><img src="/stickers/stock.webp" width="94" height="94" alt=""/><h2>还没有邮寄登记批次</h2><p>新建批次，导入员工名单，再分享专用二维码。</p></template>
    </section>
    <template v-else>
      <section class="panel mail-summary">
        <div class="batch-settings">
          <label>登记批次</label>
          <el-select :model-value="selected" @change="change" filterable aria-label="登记批次" :disabled="busy">
            <el-option v-for="b in batches" :key="b.id" :value="b.id" :label="b.name"/>
          </el-select>
          <div><span :class="batch.active?'live':'paused'">{{batch.active?'登记中':'已暂停'}}</span>
            <button :disabled="busy||loading" @click="toggle">{{batch.active?'暂停登记':'重新开放'}}</button></div>
        </div>
        <div class="counts">
          <button v-for="[k,label,n] in [['','名单人数',batch.total],['REGISTERED','已登记',batch.registered],['WAITING','未登记',batch.total-batch.registered]]"
            :key="k" :aria-pressed="status===k" @click="status=k;search()"><span>{{label}}</span><strong>{{n}}</strong></button>
        </div>
      </section>
      <section class="data-panel">
        <div class="mail-tools" ref="tools" style="scroll-margin-top:84px">
          <el-input v-model="keyword" :prefix-icon="Search" placeholder="搜索姓名、工号或部门" clearable maxlength="100" @input="queueSearch" @keyup.enter="search"/>
          <el-button :icon="Refresh" aria-label="刷新登记名单" title="刷新名单" :loading="loading" @click="load(true)"/>
          <div class="actions">
            <el-button :icon="Upload" :disabled="busy" @click="openImport">导入名单</el-button>
            <el-button type="primary" :icon="Download" :disabled="busy||!batch.registered" @click="exportRows">导出邮寄信息</el-button>
          </div>
        </div>
        <div role="status" class="hint">{{loading?'正在查询…':'符合条件 '+total+' 人'}}</div>
        <RosterPager v-if="total>30" :page="page" :total="total" :size="30" :loading="loading||busy" @go="move"/>
        <div v-loading="loading">
          <div class="table-wrap" v-if="rows.length">
            <table class="simple-table mail-table">
              <thead><tr><th>员工 / 工号</th><th>部门</th><th>登记状态</th><th>手机号</th><th>登记时间</th><th>操作</th></tr></thead>
              <tbody>
                <tr v-for="r in rows" :key="r.id">
                  <td><b>{{r.employee_name}}</b><small>{{r.employee_no}}</small></td>
                  <td>{{r.department||'未填部门'}}</td>
                  <td><span :class="r.submitted_at?'live':'paused'">{{r.submitted_at?'已登记':'未登记'}}</span></td>
                  <td :class="{empty:!r.masked_phone}">{{r.masked_phone||'—'}}</td>
                  <td :class="{empty:!r.submitted_at}">{{r.submitted_at?when(r.submitted_at).slice(0,16):'—'}}</td>
                  <td>
                    <button v-if="r.submitted_at" class="name-link" :disabled="busy" @click="readDetail(r)">查看收件信息</button>
                    <button v-else class="remove" :disabled="busy" @click="remove(r)">移出名单</button>
                  </td>
                </tr>
              </tbody>
            </table>
          </div>
          <div v-else-if="!loading" class="empty-panel">
            <p v-if="batch.total">没有符合条件的员工</p>
            <template v-else><img src="/stickers/stock.webp" alt="" width="80" height="80"/><p>请先导入本批次的登记名单。</p>
              <el-button link type="primary" @click="downloadTemplate">下载名单模板</el-button></template>
          </div>
          <el-pagination v-if="total>30" :current-page="page" :page-size="30" :total="total" :pager-count="5" layout="prev,pager,next" :disabled="loading||busy" @update:current-page="move"/>
        </div>
        <p class="hint">只导出本批次已登记的员工。表格最后一列「京东下单复制」可整格复制收件信息。</p>
      </section>
    </template>

    <el-dialog v-model="creating" width="420px" title="新建邮寄登记批次" align-center>
      <form @submit.prevent="create">
        <label>批次名称<el-input v-model="name" placeholder="填写员工能识别的活动名称" maxlength="80" show-word-limit/></label>
        <p class="hint">名称会显示在员工登记页，每批使用独立的名单和链接。</p>
      </form>
      <template #footer><el-button @click="creating=false">取消</el-button><el-button type="primary" :loading="busy" :disabled="!name.trim()" @click="create">创建批次</el-button></template>
    </el-dialog>
    <el-dialog v-model="importing" title="导入登记名单" width="516px" align-center :close-on-click-modal="false"
      :show-close="!busy" :close-on-press-escape="!busy" @closed="pending=null">
      <div class="mail-import">
        <h3>{{batch?.name}}</h3>
        <p>姓名、工号必填，部门选填。工号请设为文本，保留开头的 0。每次最多导入 1000 人。</p>
        <p>只导入这三列。相同工号和姓名会合并，已登记的地址不会被覆盖。请提前筛好本批需要邮寄的员工。</p>
        <div class="actions">
          <input ref="upload" type="file" accept=".xlsx" hidden @change="pick"/>
          <el-button :icon="Upload" :disabled="busy" @click="upload.click()">选择 Excel</el-button>
          <el-button type="primary" link @click="downloadTemplate">下载名单模板</el-button>
        </div>
        <template v-if="pending">
          <b>待导入 {{pending.rows.length}} 人，合并重复 {{pending.duplicates}} 行</b>
          <div class="table-wrap"><table class="simple-table">
            <thead><tr><th>姓名</th><th>工号</th><th>部门</th></tr></thead>
            <tbody><tr v-for="r in pending.rows" :key="r.employeeNo">
              <td>{{r.employeeName}}</td><td>{{r.employeeNo}}</td><td>{{r.department||'—'}}</td>
            </tr></tbody>
          </table></div>
        </template>
      </div>
      <template #footer><el-button @click="importing=false" :disabled="busy">取消</el-button>
        <el-button type="primary" :loading="busy" :disabled="!pending" @click="importRows">确认导入</el-button></template>
    </el-dialog>
    <el-dialog :model-value="!!detail" width="464px" title="收件信息" align-center @close="detail=null" destroy-on-close>
      <div v-if="detail" class="mail-detail">
        <p>{{detail.employee_name}} · {{detail.employee_no}} · {{detail.department||'未填部门'}}</p>
        <dl>
          <dt>收件人</dt><dd>{{detail.recipient}}</dd>
          <dt>手机号</dt><dd>{{detail.phone}}</dd>
          <dt>地址</dt><dd>{{shippingAddress(detail)}}</dd>
        </dl>
        <label>京东下单复制<textarea ref="copyArea" :value="combined" rows="3" readonly @click="$event.target.select()"></textarea></label>
        <div class="actions">
          <el-button type="danger" link :disabled="busy" @click="remove(detail,true)">退回重填</el-button>
          <el-button type="primary" :loading="copying" :icon="CopyDocument" @click="copy">复制收件信息</el-button>
        </div>
      </div>
    </el-dialog>
  </div>
</template>
<style scoped>
.mail-summary,.counts,.mail-tools,.batch-settings>div:not(.el-select),.mail-detail .actions {display:flex;align-items:center;gap:12px}
.mail-summary {padding:22px;margin-bottom:18px;gap:32px;justify-content:space-between}
.batch-settings {width:min(38%,350px);display:grid;gap:7px;font-size:14px}
.batch-settings label {font-weight:600}
.batch-settings .el-select {width:100%;min-width:0}
.live,.paused {display:inline-flex;align-items:center;gap:5px;border-radius:6px;color:#00755d;background:#e5f8f3;padding:3px 8px;font-size:13px}
.paused {color:#536580;background:#f0f4fa}
.batch-settings button,.remove {color:var(--muted);font-size:13px}
.batch-settings button:hover,.remove:hover {color:var(--primary)}
.counts {flex:1;gap:12px;justify-content:flex-end}
.counts button {flex:1;max-width:200px;display:grid;gap:6px;padding:14px 18px;background:#f5f9ff;border:1px solid #edf3fd;
  border-radius:12px;text-align:left;color:var(--muted);font-size:14px}
.counts button strong {font-size:27px;line-height:1.2;color:#113164}
.counts button[aria-pressed=true] {border-color:#8db5ff;background:#eaf3ff}
.counts button[aria-pressed=true],.counts button[aria-pressed=true] strong {color:#1156da}
.mail-tools {flex-wrap:wrap;gap:10px;margin-bottom:16px}
.mail-tools .el-input {width:min(330px,42%)}
.mail-tools .actions {margin-left:auto}
.mail-table td {overflow-wrap:anywhere;white-space:normal}
.mail-table td:last-child,.mail-table td:nth-child(3) {white-space:nowrap}
.mail-table td:nth-child(2) {max-width:205px}
.hint,.mail-import p,.mail-detail p {font-size:13px;color:var(--muted);line-height:1.7}
.hint {margin-top:14px}
.mail-import,.mail-detail {display:grid;gap:13px;overflow-wrap:anywhere;max-height:69dvh;overflow:auto}
.mail-import .table-wrap {max-height:34dvh}
.mail-detail dl {display:grid;gap:10px;grid-template-columns:4em minmax(0,1fr);padding:15px;background:#f3f8ff;border-radius:10px}
.mail-detail dt {color:var(--muted)}
.mail-detail textarea {width:100%;margin-top:6px;padding:10px;border:1px solid var(--line);border-radius:10px;resize:vertical;color:var(--navy);line-height:1.7}
.mail-detail .actions {justify-content:space-between}
.mail-admin form .el-input {margin-top:8px}
@media(max-width:1100px) {
  .counts button {padding:12px}
  .mail-summary {gap:18px}
}
@media(max-width:820px) {
  .mail-summary {align-items:stretch;padding:14px;flex-direction:column;gap:12px}
  .counts button {max-width:none}
  .batch-settings {width:100%;grid-template-columns:1fr auto;align-items:center}
  .batch-settings label {grid-area:1/1}
  .batch-settings>div:not(.el-select) {grid-area:1/2}
  .batch-settings .el-select {grid-area:2/1/3/3}
  .mail-table,.mail-table tbody {display:block}
  .mail-table thead {display:none}
  .mail-table tr {display:grid;grid-template-columns:1fr auto;align-items:center;gap:6px;border-bottom:1px solid var(--line);padding:14px 2px}
  .mail-table td {min-width:0;max-width:none;padding:0;border:0;font-size:14px}
  .mail-table td:first-child small {display:inline;margin-left:7px}
  .mail-table td:nth-child(2) {grid-area:2/1/3/3;max-width:none;color:var(--muted);font-size:13px}
  .mail-table td:nth-child(3) {grid-area:1/2;text-align:right}
  .mail-table td:nth-child(4) {grid-area:3/1}
  .mail-table td:nth-child(5) {grid-area:4/1;color:var(--muted);font-size:12px}
  .mail-table td.empty {display:none}
  .mail-table td:nth-child(6) {grid-area:3/2/5/3;text-align:right}
  .mail-table tr:has(.empty) td:nth-child(2) {grid-area:2/1}
  .mail-table tr:has(.empty) td:nth-child(6) {grid-area:2/2}
  .mail-table td:nth-child(6) button {min-height:36px}
}
@media(max-width:680px) {
  .mail-tools .el-input {flex:1;width:auto}
  .mail-tools .actions {width:100%;margin:0}
  .mail-tools .actions button {flex:1}
  .counts {gap:7px}
  .counts button {font-size:12px;padding:9px 10px}
  .counts button strong {font-size:23px}
  .mail-admin .page-heading>div:last-child {width:100%}
  .mail-admin .page-heading>div:last-child>.el-button {flex:1}
}
</style>
