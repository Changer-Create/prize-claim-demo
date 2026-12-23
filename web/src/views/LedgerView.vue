<script setup>
import { computed,onBeforeUnmount,reactive,ref,watch } from 'vue'
import { useRoute } from 'vue-router'
import { Download,Search } from '@element-plus/icons-vue'
import { api,report,errorMessage } from '../api/client.js'
import { exportLedger } from '../api/excel.js'
import { useStock } from '../api/useStock.js'
import { fmt,kinds,signed,tone,when,canReverse } from '../domain.js'
const route=useRoute()
const {all}=useStock()
const filter=reactive({itemId:Number(route.query.item)||null,kind:'',keyword:''})
const dates=ref([]), page=ref(1), size=30, result=ref({total:0,items:[]})
const loading=ref(false),failed=ref(''),busy=ref(false),exporting=ref(false)
const payload=computed(()=>({...filter,from:dates.value?.[0],to:dates.value?.[1]}))
let last=0,timer
function reload(first=true) {
  const seq=++last
  if(first){page.value=1;result.value.high=undefined}
  failed.value=''
  loading.value=true
  clearTimeout(timer)
  timer=setTimeout(async()=>{
    try {
      const {data}=await api.post('/inventory/ledger',{...payload.value,page:page.value,size,high:result.value.high})
      if (seq===last) result.value=data
    } catch(e) {if(seq===last) failed.value=errorMessage(e)} finally {if(seq===last) loading.value=false}
  },200)
}
watch(payload,()=>reload(),{immediate:true})
onBeforeUnmount(()=>clearTimeout(timer))
async function reverse(row) {
  if (busy.value) return
  busy.value=true
  try {
    const {value}=await ElMessageBox.prompt('原单 #'+row.id+'　'+row.item_name+'，冲正后实存将变化 '+signed(-row.delta)+' '+row.unit+'。原流水保留。','冲正流水',{
      confirmButtonText:'确认冲正',cancelButtonText:'取消',inputPlaceholder:'填写冲正原因',
      inputValidator:v=>Boolean(v?.trim() && v.length<=500) || '请填写 1 至 500 字的原因',type:'warning'
    })
    await api.post('/inventory/movements',{requestId:crypto.randomUUID(),kind:'REVERSE',movementId:row.id,note:value})
    ElMessage.success('已记录冲正流水')
    reload()
  } catch(e){report(e)} finally {busy.value=false}
}
async function download(){
  exporting.value=true
  try{
    const rows=[], query={...payload.value,high:result.value.high,size:500}
    const total=result.value.total
    if(total>50000) throw new Error('请缩小日期范围，每次可导出 5 万条流水')
    for(let n=1;rows.length<total;n++){
      const {data}=await api.post('/inventory/ledger',{...query,page:n})
      if(!data.items.length) throw new Error('流水已变化，请刷新重试')
      rows.push(...data.items)
    }
    await exportLedger(rows)
  } catch(e){report(e)} finally {exporting.value=false}
}
</script>
<template>
  <section>
    <div class="page-heading"><h1>出入库流水</h1>
      <el-button type="primary" :icon="Download" :disabled="loading || !result.total || !!failed" :loading="exporting" @click="download">导出筛选结果</el-button>
    </div>
    <div class="panel content-panel">
      <div class="filters">
        <el-input v-model="filter.keyword" clearable :prefix-icon="Search" placeholder="搜索物品、活动、去向或单号"/>
        <el-select v-model="filter.itemId" clearable filterable placeholder="全部物品"><el-option v-for="i in all" :key="i.id" :value="i.id" :label="i.name"/></el-select>
        <el-select v-model="filter.kind" clearable placeholder="全部类型">
          <el-option label="所有入库" value="IN"/><el-option label="所有出库" value="OUT"/><el-option label="所有预留变化" value="HOLD"/>
          <el-option v-for="(label,k) in kinds" :key="k" :value="k" :label="label"/>
        </el-select>
        <el-date-picker v-model="dates" type="daterange" value-format="YYYY-MM-DD" range-separator="至" start-placeholder="开始日期" end-placeholder="结束日期"/>
        <span>共 {{result.total}} 条</span>
      </div>
      <el-alert v-if="failed" type="error" :title="failed" :closable="false"/>
      <div v-else v-loading="loading" class="table-wrap ledger">
        <table class="simple-table mobile-rows ledger-list">
          <thead><tr><th>时间 / 流水号</th><th>物品名称</th><th>类型</th><th>实存变化</th><th>预留变化</th><th>结存 / 可用</th><th>来源或去向 / 备注</th><th>操作人</th><th>操作</th></tr></thead>
          <tbody>
            <tr v-for="m in result.items" :key="m.id">
              <td>{{when(m.created_at)}}<small>#{{m.id}}</small></td>
              <td><b>{{m.item_name}}</b><small>{{m.sku}}</small></td>
              <td><span class="chip" :class="tone(m)">{{kinds[m.kind]}}</span></td>
              <td data-label="实存变化"><b :class="m.delta?tone(m):''">{{signed(m.delta)}}</b></td><td data-label="预留变化">{{signed(m.reserved_delta)}}</td>
              <td data-label="结存 / 可用">{{fmt(m.balance)}} / {{fmt(m.balance-m.held)}} {{m.unit}}</td>
              <td class="wrap-note">{{m.activity_name||m.party||'—'}}<small>{{m.note}} {{m.record_id?'· 中奖记录 #'+m.record_id:''}}</small></td><td data-label="操作人">{{m.actor}}</td>
              <td class="row-actions">
                <span v-if="m.reversed_by">已冲正 #{{m.reversed_by}}</span>
                <span v-else-if="m.reverses">原单 #{{m.reverses}}</span>
                <button v-else-if="canReverse(m)" :disabled="busy" @click="reverse(m)">冲正</button>
                <span v-else>—</span>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <div v-if="!result.total && !loading && !failed" class="no-results"><img class="mascot" src="/stickers/check.webp" width="96" height="96" alt=""/>暂无符合条件的流水</div>
      <el-pagination v-if="result.total>size" v-model:current-page="page" :page-size="size" :total="result.total" layout="prev,pager,next" @current-change="reload(false)"/>
      <p class="hint">时间按北京时间显示。活动和申领预留只影响可用数量，核销和申领发放同时减少实存和预留。这两类业务流水不能直接冲正。</p>
    </div>
  </section>
</template>
