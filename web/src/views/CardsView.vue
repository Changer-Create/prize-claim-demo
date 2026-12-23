<script setup>
import { computed, onBeforeUnmount, onMounted, reactive, ref } from 'vue'
import { Calendar, CreditCard, Download, Document, Refresh, Search, Upload } from '@element-plus/icons-vue'
import { api, errorMessage, report } from '../api/client.js'
import { downloadCardTemplate } from '../api/cardTemplate.js'
import { actions, outcomes, phases, schedulePayload, shanghaiInput, stageCounts } from '../cardBatch.js'
import { exportPendingCards } from '../cardRoster.js'
import { when } from '../domain.js'
import CardRoster from '../components/CardRoster.vue'
import '../styles/card-batches.css'

const path = b => '/cards/batches/' + b.id
const batches = ref([]), loading = ref(false), failed = ref(false), roster = ref(null), qr = ref(null)
const search = ref(''), phase = ref(''), working = ref(''), downloadId = ref(null)
const visible = computed(() => batches.value.filter(b => (!phase.value || phase.value === b.phase)
  && b.name.toLowerCase().includes(search.value.trim().toLowerCase())))
const phaseTone = { DRAFT:'neutral', OPEN:'plus', SCHEDULED:'scheduled', PAUSED:'hold', ENDED:'neutral' }
const time = v => when(v).slice(0,16)
function windowLabel(b) {
  if(b.opens_at && b.closes_at) return time(b.opens_at)+' 至 '+time(b.closes_at)
  if(b.opens_at) return time(b.opens_at)+' 开放，长期有效'
  if(b.closes_at) return '截止至 '+time(b.closes_at)
  return b.phase==='DRAFT'?'发布后开放，长期有效':'长期有效'
}
const rate = b => b.total ? Math.floor(100*b.confirmed/b.total) : 0
let loadVersion = 0, qrVersion = 0, autoRefresh, disposed = false
async function load(silent=false) {
  const version = ++loadVersion
  clearTimeout(autoRefresh)
  if(!silent) loading.value = true
  try {
    const {data} = await api.get('/cards/batches')
    if(version!==loadVersion) return
    if(!data.every(b=>b.phase && b.confirmed!=null)) throw new Error('京东卡服务正在升级，请稍后刷新')
    batches.value = data
    failed.value = false
  } catch(e) {
    if(version!==loadVersion) return
    if(!silent || !batches.value.length) { failed.value=true; report(e) }
  } finally {
    if(version===loadVersion) {
      loading.value = false
      autoRefresh = setTimeout(()=>{ if(!document.hidden) load(true) },60000)
    }
  }
}
function refreshOnReturn() { if(!document.hidden && !loading.value) load(true) }
onMounted(()=>{load();document.addEventListener('visibilitychange',refreshOnReturn)})
onBeforeUnmount(()=>{
  disposed = true; ++loadVersion; ++qrVersion; ++logVersion
  clearTimeout(autoRefresh)
  document.removeEventListener('visibilitychange',refreshOnReturn)
})

const upload = ref(false), file = ref(null), batchName = ref(''), validation = ref(null), problem = ref('')
const submitting = ref(''), sourceFile = ref(null)
function resetValidation() { validation.value = null; problem.value = '' }
function clearUpload() {
  resetValidation()
  sourceFile.value=null
  batchName.value=''
  if(file.value) file.value.value=''
}
function chooseFile() {
  resetValidation()
  const f=file.value?.files?.[0]
  sourceFile.value=null
  if(!f) return
  if(!/\.xlsx?$/i.test(f.name) || f.size>5242880) {
    problem.value='请选择 5 MB 以内的 .xlsx 或 .xls 文件'
    file.value.value=''
    return
  }
  sourceFile.value=f
}
async function importCards(preview) {
  if(submitting.value) return
  const name=batchName.value.trim(), source=sourceFile.value
  if(!source || !name) { problem.value='请填写批次名称并选择文件'; return }
  if(!preview && (!validation.value || validation.value.invalid)) return
  submitting.value=preview?'preview':'save'
  problem.value=''
  try {
    const form=new FormData()
    form.append('file',source)
    form.append('name',name)
    const {data}=await api.post('/cards/batches'+(preview?'/preview':''),form)
    if(disposed) return
    if(preview) { validation.value=data; return }
    upload.value=false
    search.value=''; phase.value=''
    ElMessage.success('已导入 '+data.total+' 张京东卡。请核对分配后发布批次')
    await load()
  } catch(e) {
    validation.value=e.response?.data?.errors ? e.response.data : null
    problem.value=validation.value?'':errorMessage(e)
    if(!preview && !e.response) await load()
  } finally { submitting.value='' }
}
function template() {
  downloadCardTemplate().catch(report)
}

const schedule = ref(null), scheduleAction=ref(''), formError=ref('')
function editSchedule(b, action) {
  formError.value=''
  scheduleAction.value=action
  schedule.value={...b, opens:shanghaiInput(b.opens_at),closes:shanghaiInput(b.closes_at)}
}
async function saveSchedule() {
  if(working.value) return
  const b=schedule.value, action=scheduleAction.value
  formError.value=''
  working.value=action
  try {
    const body=schedulePayload(b,action)
    const {data}=await api.patch(path(b),body)
    schedule.value=null
    phase.value=''; search.value=''
    ElMessage.success('已保存，批次状态为「'+phases[data.phase]+'」')
    await load()
  } catch(e) {
    formError.value=errorMessage(e)
    if(e.response?.status===409 || !e.response) await load(true)
  } finally { working.value='' }
}
async function toggle(b) {
  if(working.value) return
  const pause=b.enabled, label=pause?'暂停领取':'恢复领取'
  working.value='toggle'
  try {
    const note=pause?'暂停后将停止本批次的新查询、查看和确认。':'恢复后，员工可在设定时间内查询和领取。'
    await ElMessageBox.confirm('「'+b.name+'」'+note,label,{confirmButtonText:label,cancelButtonText:'取消'})
    await api.patch(path(b),{action:pause?'pause':'resume',revision:b.revision})
    await load()
  } catch(e) {report(e); if(e?.response || e instanceof Error) await load(true)}
  finally {working.value=''}
}
async function showQR(b) {
  const version=++qrVersion
  qr.value={name:b.name,phase:b.phase}
  try {
    const {data}=await api.get(path(b)+'/qr')
    if(version===qrVersion) qr.value={name:b.name,phase:b.phase,...data}
  } catch(e) {
    if(version===qrVersion) { qr.value=null;report(e) }
  }
}
function closeQR(){ ++qrVersion;qr.value=null }
async function copy() {
  try {await navigator.clipboard.writeText(qr.value.url);ElMessage.success('领取链接已复制')}
  catch {ElMessage.warning('请选中链接手动复制')}
}
async function download(b) {
  if(downloadId.value!=null) return
  downloadId.value=b.id
  try {await exportPendingCards(b,{isCurrent:()=>!disposed})} finally {downloadId.value=null}
}

const showLogs=ref(false), logs=ref([]), total=ref(0), logLoading=ref(false)
const filters=reactive({batchId:'',result:'',keyword:'',page:1,pageSize:50})
let logVersion=0
async function loadLogs(page=1) {
  const serial=++logVersion
  filters.page=page
  logLoading.value=true
  try {
    const {data}=await api.get('/cards/query-logs',{params:{...filters,batchId:filters.batchId||'',result:filters.result||''}})
    if(serial!==logVersion) return
    logs.value=data.items;total.value=data.total
  } catch(e) {
    if(serial===logVersion) {logs.value=[];total.value=0;report(e)}
  } finally { if(serial===logVersion) logLoading.value=false }
}
function openLogs(b) {
  logs.value=[];total.value=0
  Object.assign(filters,{batchId:b?.id||'',result:'',keyword:''})
  showLogs.value=true
  loadLogs()
}
function closeLogs(){++logVersion;logs.value=[]; logLoading.value=false}
function tails(row) {
  return row.card_refs.filter(c=>!filters.batchId || String(c.batch_id)===String(filters.batchId)).map(c=>c.card_last4).join('、')||'—'
}
</script>
<template>
  <section class="jd-admin">
    <div class="page-heading">
      <div><h1>京东卡管理</h1><p>按批次分配电子卡，员工查看卡密后逐张确认领取</p></div>
      <div class="actions">
        <el-button :icon="Document" @click="openLogs()">查询日志</el-button>
        <el-button :icon="Download" @click="template">下载模板</el-button>
        <el-button type="primary" :icon="Upload" @click="clearUpload(); upload=true">导入京东卡</el-button>
      </div>
    </div>
    <div class="jd-toolbar">
      <el-input v-model="search" clearable :prefix-icon="Search" placeholder="搜索批次名称" aria-label="搜索批次名称"/>
      <el-select v-model="phase" placeholder="全部状态" aria-label="批次状态" clearable>
        <el-option v-for="(name,k) in phases" :key="k" :value="k" :label="name"/>
      </el-select>
      <span>共 {{visible.length}} 个批次</span>
      <el-button :icon="Refresh" :loading="loading" @click="load()">刷新</el-button>
    </div>
    <div v-loading="loading" class="jd-list">
      <article v-for="b in visible" :key="b.id" class="panel jd-batch">
        <header>
          <div class="jd-identity">
            <span class="jd-symbol"><CreditCard/></span>
            <div><h2>{{b.name}}</h2><p>{{b.people}} 人 · {{b.total}} 张卡</p></div>
            <span class="chip" :class="phaseTone[b.phase]">{{phases[b.phase]}}</span>
          </div>
          <div class="jd-window"><Calendar/><div>
            <span>{{windowLabel(b)}}</span>
            <small>北京时间</small>
          </div></div>
        </header>
        <div class="jd-progress">
          <div class="jd-ratio"><strong>{{rate(b)}}<small>%</small></strong><span>确认领取率</span></div>
          <div class="jd-chart">
            <div class="jd-meter" aria-hidden="true">
              <i v-for="s in stageCounts(b)" :key="s.name" :style="{width:s.value/b.total*100+'%', background:s.color}"></i>
            </div>
            <dl><div v-for="s in stageCounts(b)" :key="s.name">
              <dt><i :style="{background:s.color}"></i>{{s.name}}</dt><dd>{{s.value}}</dd>
            </div></dl>
          </div>
        </div>
        <p v-if="b.historical" class="jd-history">含 {{b.historical}} 张旧版已查询卡。历史查询曾返回卡密，分配已锁定，未自动确认领取。</p>
        <footer>
          <el-button type="primary" @click="roster=b">名单管理</el-button>
          <el-button v-if="b.phase==='DRAFT'" type="primary" plain @click="editSchedule(b,'publish')">发布批次</el-button>
          <el-button v-else @click="showQR(b)">领取二维码</el-button>
          <el-button @click="editSchedule(b,'save')">批次设置</el-button>
          <button v-if="['SCHEDULED','OPEN','PAUSED'].includes(b.phase)" class="jd-action" :class="{pause:b.enabled}"
            :disabled="!!working" @click="toggle(b)">{{b.enabled?'暂停领取':'恢复领取'}}</button>
          <button class="jd-action" @click="openLogs(b)">日志</button>
          <el-button :icon="Download" class="jd-export" :disabled="downloadId!=null" :loading="downloadId===b.id"
            @click="download(b)">导出未领取名单</el-button>
        </footer>
      </article>
      <div v-if="!visible.length && !loading" class="panel no-results">
        {{failed?'批次读取失败，请点击刷新':batches.length?'没有符合条件的批次':'暂无卡券批次，请下载模板后导入'}}
      </div>
    </div>
    <p v-if="batches.length" class="jd-footnote">各状态按卡片当前进度统计。未领取名单含所有未确认的卡片，确认领取不代表已消费。</p>
    <CardRoster v-if="roster" :batch="roster" @close="roster=null" @changed="load()"/>
    <el-dialog v-model="upload" title="导入京东卡" class="jd-upload" width="610px" destroy-on-close
      :close-on-click-modal="false" :show-close="!submitting" :close-on-press-escape="!submitting" @closed="clearUpload">
      <p class="jd-caption">先检查名单，再导入待发布批次。员工暂时查不到新卡。</p>
      <el-form label-position="top" @submit.prevent>
        <el-form-item label="批次名称" required>
          <el-input v-model="batchName" maxlength="120" placeholder="例如，十二月员工福利" :disabled="!!submitting" @input="resetValidation"/>
        </el-form-item>
        <el-form-item label="分配名单" required>
          <input type="file" ref="file" aria-label="分配名单" accept=".xlsx,.xls" :disabled="!!submitting" @change="chooseFile"/>
        </el-form-item>
      </el-form>
      <p class="jd-caption">一张工作表，每张卡一行。模板已设为文本，请仅粘贴值。旧模板请删除示例行。最多 10,000 行，文件不超过 5 MB。</p>
      <p v-if="problem" role="alert" class="jd-error">{{problem}}</p>
      <template v-if="validation">
        <section v-if="validation.invalid" class="jd-errors" role="alert">
          <strong>{{validation.invalid}} 行需要修正，请重新选择文件</strong>
          <small v-if="validation.invalid>validation.errors.length">先显示前 {{validation.errors.length}} 行问题</small>
          <ul><li v-for="e in validation.errors" :key="e.line">第 {{e.line}} 行 · {{e.reason}}</li></ul>
        </section>
        <section v-else class="jd-preview">
          <strong>检查通过 · {{validation.people}} 人，{{validation.total}} 张</strong>
          <small>仅展示前 {{validation.samples.length}} 行，卡密不展示</small>
          <div class="table-wrap"><table class="simple-table"><thead><tr>
            <th>行号</th><th>姓名</th><th>工号</th><th>卡号尾号</th>
          </tr></thead><tbody><tr v-for="s in validation.samples" :key="s.line">
            <td>{{s.line}}</td><td>{{s.name}}</td><td>{{s.employeeNo}}</td><td>{{s.last4}}</td>
          </tr></tbody></table></div>
        </section>
      </template>
      <template #footer>
        <el-button :disabled="!!submitting" @click="upload=false">取消</el-button>
        <el-button v-if="validation && !validation.invalid" type="primary" :loading="!!submitting" @click="importCards(false)">导入待发布批次</el-button>
        <el-button v-else type="primary" :loading="!!submitting" @click="importCards(true)">检查并预览</el-button>
      </template>
    </el-dialog>

    <el-dialog :model-value="!!schedule" :title="scheduleAction==='publish'?'发布批次':'批次设置'" width="515px"
      :close-on-click-modal="false" :show-close="!working" :close-on-press-escape="!working" @close="schedule=null">
      <form v-if="schedule" class="jd-settings" @submit.prevent @input="formError=''">
        <label>批次名称<el-input v-model="schedule.name" maxlength="120" aria-label="批次名称"/></label>
        <label>开放时间（北京时间）<input type="datetime-local" v-model="schedule.opens" aria-label="开放时间"/></label>
        <label>截止时间（北京时间）<input type="datetime-local" v-model="schedule.closes" aria-label="截止时间"/></label>
        <p class="jd-caption">开放时间留空则发布后立即开放，截止时间留空则长期有效。到期后将关闭该批次的查询、查看和确认。</p>
        <p v-if="scheduleAction==='publish'" class="jd-confirm">将向 {{schedule.people}} 人发放 {{schedule.total}} 张卡，请核对名单后发布。</p>
        <p v-else-if="!schedule.published_at" class="jd-confirm">保存后仍为待发布，需点击「发布批次」才会生效。</p>
        <p v-else-if="schedule.phase==='ENDED'" class="jd-confirm">延长截止时间后，需点击「恢复领取」重新开放。</p>
        <p v-else-if="schedule.enabled" class="jd-confirm">此批次已发布，修改后的时间将立即生效。</p>
        <p v-if="formError" class="jd-error" role="alert">{{formError}}</p>
      </form>
      <template #footer>
        <el-button :disabled="!!working" @click="schedule=null">取消</el-button>
        <el-button type="primary" :loading="!!working" @click="saveSchedule">{{scheduleAction==='publish'?'确认发布':'保存设置'}}</el-button>
      </template>
    </el-dialog>

    <el-dialog :model-value="!!qr" @close="closeQR" title="批次领取二维码" width="455px">
      <div v-if="qr" class="jd-qr">
        <h3>{{qr.name}}</h3>
        <p v-if="qr.phase!=='OPEN'">当前{{phases[qr.phase]}}，仅在开放期间可领取。</p>
        <template v-if="qr.qr">
          <img :src="qr.qr" alt="批次领取二维码"/>
          <el-input aria-label="领取链接" :model-value="qr.url" readonly>
            <template #append><el-button @click="copy">复制链接</el-button></template>
          </el-input>
          <a :href="qr.qr" :download="qr.name+'-领取二维码.png'">下载二维码</a>
        </template>
        <p v-else>正在加载二维码…</p>
      </div>
    </el-dialog>

    <el-dialog v-model="showLogs" title="京东卡查询日志" class="jd-logs" width="1180px" destroy-on-close
      @close="closeLogs">
      <div class="filters">
        <el-input clearable placeholder="姓名、工号或 IP" v-model="filters.keyword" @keyup.enter="loadLogs()" @clear="loadLogs()"/>
        <el-select v-model="filters.batchId" clearable placeholder="全部批次" @change="loadLogs()">
          <el-option v-for="b in batches" :key="b.id" :label="b.name" :value="b.id"/>
        </el-select>
        <el-select v-model="filters.result" clearable placeholder="全部结果" @change="loadLogs()">
          <el-option v-for="(label,v) in outcomes" :key="v" :label="label" :value="v"/>
        </el-select>
        <el-button type="primary" @click="loadLogs()">查询</el-button><span>共 {{total}} 条</span>
      </div>
      <el-table v-loading="logLoading" :data="logs" max-height="52vh">
        <el-table-column label="操作时间" min-width="166"><template #default="{row}">{{when(row.queried_at)}}</template></el-table-column>
        <el-table-column label="姓名" prop="employee_name" min-width="90"/>
        <el-table-column label="工号" prop="employee_no" min-width="106"/>
        <el-table-column label="批次" prop="batch_name" min-width="150"/>
        <el-table-column label="操作" min-width="106"><template #default="{row}">{{actions[row.action]||'查询卡片'}}</template></el-table-column>
        <el-table-column label="结果" min-width="130"><template #default="{row}"><span :title="row.result_message">{{outcomes[row.result]||row.result}}</span></template></el-table-column>
        <el-table-column label="卡号尾号" min-width="120"><template #default="{row}">{{tails(row)}}</template></el-table-column>
        <el-table-column label="来源 IP" prop="source_ip" min-width="140"/>
      </el-table>
      <el-pagination v-model:current-page="filters.page" layout="prev,pager,next" :pager-count="5" :page-size="50" :total="total" @current-change="loadLogs"/>
    </el-dialog>
  </section>
</template>
