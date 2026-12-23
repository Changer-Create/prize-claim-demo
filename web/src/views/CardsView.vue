<script setup>
import { onMounted,reactive,ref } from 'vue'
import { api,report } from '../api/client.js'
import { when } from '../domain.js'
import { exportBook,cardColumns } from '../api/excel.js'
const batches=ref([]),records=ref(null),qr=ref(null),busy=ref(false),loading=ref(false)
const file=ref(),name=ref(''),upload=ref(false),showLogs=ref(false),logs=ref([]),total=ref(0)
const filters=reactive({batchId:'',result:'',keyword:'',page:1,pageSize:50})
const results={SUCCESS:'查询成功',NO_MATCH:'姓名工号不匹配',INCOMPLETE:'信息不完整',UNAVAILABLE:'入口不可用',RATE_LIMITED:'查询限频',ERROR:'查询异常'}
async function load(){
  loading.value=true
  try{batches.value=(await api.get('/cards/batches')).data}
  catch(e){report(e)}finally{loading.value=false}
}
function path(b){return '/cards/batches/'+b.id}
async function change(b){
  try{
    await ElMessageBox.confirm((b.enabled?'暂停后员工将无法查看本批次的卡片。':'确认恢复此批次的员工查询？'),b.enabled?'暂停发放':'恢复发放')
    await api.patch(path(b),{enabled:!b.enabled})
    await load()
  }catch(e){report(e)}
}
async function showQR(b){
  try{qr.value=(await api.get(path(b)+'/qr')).data}
  catch(e){report(e)}
}
async function recordList(b){
  try{records.value=(await api.get(path(b)+'/records')).data}catch(e){report(e)}
}
async function importCards(){
  if(busy.value) return
  const source=file.value?.files?.[0]
  if(!source || !name.value.trim()) return ElMessage.warning('请填写批次名并选择文件')
  if(source.size>5242880) return ElMessage.warning('文件不能超过 5 MB')
  busy.value=true
  try {
    await ElMessageBox.confirm('该批次上传成功后将开放查询，请确认分配无误。','确认导入',{type:'warning'})
    const form=new FormData();form.append('file',source);form.append('name',name.value)
    await api.post('/cards/batches',form)
    ElMessage.success('整批导入成功')
    name.value='';upload.value=false
    await load()
  }catch(e){report(e)}finally{busy.value=false}
}
let request=0
async function loadLogs(page=1){
  const serial=++request
  filters.page=page
  try {
    const {data}=await api.get('/cards/query-logs',{params:{...filters,batchId:filters.batchId||'',result:filters.result||''}})
    if(serial!==request) return
    logs.value=data.items;total.value=data.total
  } catch(e){report(e)}
}
function openLogs(batch){
  logs.value=[];total.value=0
  Object.assign(filters,{batchId:batch?.id||'',result:'',keyword:''})
  showLogs.value=true
  loadLogs()
}
function template(){exportBook('京东卡导入模板',cardColumns,[['示例员工','001001','替换为卡号','替换为卡密']]).catch(report)}
async function copy(){try{await navigator.clipboard.writeText(qr.value.url);ElMessage.success('已复制')}catch{ElMessage.warning('请手动复制')}}
onMounted(load)
</script>
<template>
  <section>
    <div class="page-heading">
      <h1>京东卡管理</h1>
      <div class="actions"><el-button @click="openLogs()">查询日志</el-button><el-button @click="template">下载模板</el-button><el-button type="primary" @click="upload=true">导入京东卡</el-button></div>
    </div>
    <div class="panel content-panel" v-loading="loading">
      <div class="table-wrap">
        <table class="simple-table mobile-rows cards-list">
          <thead><tr><th>批次名称</th><th>入口</th><th>总数</th><th>已查看</th><th>未查看</th><th>导入时间</th><th>操作</th></tr></thead>
          <tbody><tr v-for="b in batches" :key="b.id">
            <td><b>{{b.name}}</b></td><td><span :class="['chip',b.enabled?'plus':'neutral']">{{b.enabled?'开放中':'已暂停'}}</span></td>
            <td data-label="总数">{{b.total}}</td><td data-label="已查看">{{b.viewed}}</td><td data-label="未查看">{{b.total-b.viewed}}</td><td data-label="导入时间">{{when(b.created_at)}}</td>
            <td class="row-actions"><button @click="showQR(b)">二维码</button><button @click="recordList(b)">名单</button><button @click="openLogs(b)">日志</button>
              <button :class="{danger:b.enabled}" @click="change(b)">{{b.enabled?'暂停':'恢复'}}</button></td>
          </tr></tbody>
        </table>
      </div>
      <p v-if="!batches.length && !loading" class="no-results">暂无卡券批次</p>
      <p class="hint">电子卡券按批次分配并单独统计。已查看表示员工已成功查询，不能代表消费状态。</p>
    </div>
    <el-dialog v-model="upload" title="导入京东卡" width="490px" destroy-on-close :close-on-click-modal="false">
      <el-form label-position="top" @submit.prevent>
        <el-form-item label="批次名称" required><el-input v-model="name" maxlength="120"/></el-form-item>
        <el-form-item label="分配名单" required><input type="file" ref="file" accept=".xlsx,.xls" style="max-width:100%"/></el-form-item>
        <p class="hint">表头为姓名、工号、卡号、卡密。请使用文本格式保留前导零，核对后导入。</p>
      </el-form>
      <template #footer><el-button @click="upload=false">取消</el-button><el-button type="primary" :loading="busy" @click="importCards">确认导入</el-button></template>
    </el-dialog>
    <el-dialog :model-value="!!qr" @close="qr=null" title="批次领取二维码" width="455px">
      <div class="qr-content" v-if="qr"><img :src="qr.qr" alt="批次领取二维码"/><el-input :model-value="qr.url" readonly><template #append><el-button @click="copy">复制链接</el-button></template></el-input><a :href="qr.qr" download="批次二维码.png">下载二维码</a></div>
    </el-dialog>
    <el-dialog :model-value="!!records" @close="records=null" title="批次领取名单" width="690px">
      <el-table v-if="records" :data="records" max-height="58vh">
        <el-table-column label="姓名" prop="employee_name" min-width="120"/><el-table-column label="工号" prop="employee_no" min-width="120"/>
        <el-table-column label="首次查看时间" min-width="185"><template #default="{row}">{{row.first_viewed_at?when(row.first_viewed_at):'未查看'}}</template></el-table-column>
      </el-table>
    </el-dialog>
    <el-dialog v-model="showLogs" title="京东卡查询日志" width="1100px" destroy-on-close>
      <div class="filters">
        <el-input clearable placeholder="姓名、工号或 IP" v-model="filters.keyword" @keyup.enter="loadLogs()"/>
        <el-select v-model="filters.batchId" clearable placeholder="全部批次"><el-option v-for="b in batches" :key="b.id" :label="b.name" :value="b.id"/></el-select>
        <el-select v-model="filters.result" clearable placeholder="全部结果"><el-option v-for="(label,v) in results" :key="v" :label="label" :value="v"/></el-select>
        <el-button type="primary" @click="loadLogs()">查询</el-button><span>共 {{total}} 条</span>
      </div>
      <el-table :data="logs" max-height="50vh">
        <el-table-column label="查询时间" min-width="172"><template #default="{row}">{{when(row.queried_at)}}</template></el-table-column>
        <el-table-column label="姓名" prop="employee_name" min-width="96"/><el-table-column label="工号" prop="employee_no" min-width="105"/>
        <el-table-column label="入口批次" prop="batch_name" min-width="150"/>
        <el-table-column label="查询结果" min-width="150"><template #default="{row}"><span :title="row.result_message">{{results[row.result]||row.result}}</span></template></el-table-column>
        <el-table-column label="卡号末四位" min-width="135"><template #default="{row}">{{row.card_refs.map(c=>c.card_last4).join('、')||'—'}}</template></el-table-column>
        <el-table-column label="来源 IP" prop="source_ip" min-width="155"/>
      </el-table>
      <el-pagination v-model:current-page="filters.page" layout="prev,pager,next" :page-size="50" :total="total" @current-change="loadLogs"/>
    </el-dialog>
  </section>
</template>
