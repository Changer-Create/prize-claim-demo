<script setup>
import { ref, onMounted, onBeforeUnmount, watch } from 'vue'
import { Refresh, Search } from '@element-plus/icons-vue'
import { api, errorMessage, report } from '../api/client.js'
import { when } from '../domain.js'
import { shopStates } from '../shop.js'

const emit=defineEmits(['count','updated'])
const status=ref(''), keyword=ref(''), page=ref(1), pageSize=20
const rows=ref([]), counts=ref({}), total=ref(0), loading=ref(false), error=ref(''), busy=ref(false)
const actions={
  APPROVE:['通过并预留','将预留对应库存，发放实物时再确认出库。','审批通过，已预留库存'],
  REJECT:['拒绝申领','申领单将关闭，不影响库存。','已拒绝申领'],
  ISSUE:['确认出库','请确认实物已经交给申领人。确认后将扣减实存并记入出库流水。','已确认出库'],
  CANCEL:['撤销预留','申领单将关闭，所预留的库存将恢复为可用。','已撤销申领并释放库存']
}
let serial=0, delay
async function load(){
  clearTimeout(delay)
  const current=++serial
  loading.value=true
  error.value=''
  try {
    const {data}=await api.post('/inventory/shop/requests',{status:status.value,keyword:keyword.value,page:page.value,size:pageSize})
    if(current!==serial)return
    total.value=data.total
    counts.value=data.counts
    emit('count',data.counts.PENDING||0)
    if(page.value>1 && data.total<=(page.value-1)*pageSize){page.value--;return}
    rows.value=data.items
  } catch(e) {
    if(current===serial)error.value=errorMessage(e)
  } finally{if(current===serial)loading.value=false}
}
function search(){
  clearTimeout(delay)
  if(page.value!==1)page.value=1
  else load()
}
watch(keyword,()=>{clearTimeout(delay);delay=setTimeout(search,300)})
watch(status,search)
watch(page,load)
onMounted(load)
onBeforeUnmount(()=>{clearTimeout(delay);serial++})
defineExpose({load})
const details=row=>row.lines||[row]
const blocked=row=>details(row).some(l=>!l.enabled||l.available<l.quantity)
async function decide(row,action){
  if(busy.value)return
  const [title,message,success]=actions[action]
  busy.value=true
  try{
    await ElMessageBox.confirm('#'+row.id+' · '+row.department+' / '+row.applicant+' · '+details(row).map(l=>l.item_name+' × '+l.quantity).join('、')+'。'+message,title+'？',{
      confirmButtonText:title,cancelButtonText:'返回',type:['REJECT','CANCEL','ISSUE'].includes(action)?'warning':'info'
    })
    await api.post('/inventory/shop/review',{id:row.id,action,lineCount:details(row).length})
    ElMessage.success(success)
  } catch(e) {
    if(e==='cancel'||e==='close')return
    report(e)
  } finally {busy.value=false}
  emit('updated')
  await load()
}
</script>
<template>
  <div class="inbox">
    <div class="inbox-filters">
      <el-input v-model="keyword" placeholder="搜索姓名、部门、物品或单号" :prefix-icon="Search" clearable maxlength="100" @keyup.enter="search"/>
      <el-select v-model="status" aria-label="申领单状态" placeholder="全部状态" clearable>
        <el-option v-for="[k,v] in Object.entries(shopStates)" :key="k" :label="v+'（'+(counts[k]||0)+'）'" :value="k"/>
      </el-select>
      <el-button :icon="Refresh" :loading="loading" @click="load">刷新</el-button>
    </div>
    <div v-if="error" class="empty-panel">{{error}} <el-button @click="load">重试</el-button></div>
    <div v-else v-loading="loading">
      <section v-for="r in rows" :key="r.id" class="request">
        <div class="request-meta">
          <span class="state" :class="r.status">{{shopStates[r.status]}}</span>
          <span>申领单 #{{r.id}}</span><span>{{when(r.created_at)}}</span>
        </div>
        <div class="request-detail">
          <div class="request-text">
            <div v-for="(line,i) in details(r)" :key="i" class="review-line">
              <h3>{{line.item_name}} × {{line.quantity}}</h3>
              <small v-if="r.status==='PENDING'" :class="{minus:blocked(line)}">
                {{!line.enabled?'货品已下架或暂停申领':('可用 '+line.available+(line.available<line.quantity?'，库存不足':''))}}
              </small>
            </div>
            <p><b>{{r.applicant}}</b> · {{r.department}}</p><p class="why">{{r.reason}}</p>
            <small v-if="r.reviewed_at">{{r.status==='REJECTED'?'拒绝':'审批通过'}} · {{r.reviewer}} · {{when(r.reviewed_at)}}</small>
            <small v-if="r.closed_at">{{r.status==='CANCELLED'?'撤销':'发放'}} · {{r.closer}} · {{when(r.closed_at)}}</small>
          </div>
          <div class="actions">
            <template v-if="r.status==='PENDING'">
              <el-button :disabled="busy" @click="decide(r,'REJECT')">拒绝</el-button>
              <el-button type="primary" :disabled="busy||blocked(r)" @click="decide(r,'APPROVE')">通过并预留</el-button>
            </template>
            <template v-if="r.status==='APPROVED'">
              <el-button :disabled="busy" @click="decide(r,'CANCEL')">撤销预留</el-button>
              <el-button type="primary" :disabled="busy" @click="decide(r,'ISSUE')">确认出库</el-button>
            </template>
          </div>
        </div>
      </section>
      <p v-if="!loading&&!rows.length" class="empty-panel">{{keyword||status?'没有符合条件的申领单':'暂无申领单'}}</p>
      <el-pagination v-if="total>pageSize" v-model:current-page="page" :page-size="pageSize" :total="total" layout="prev,pager,next"/>
    </div>
  </div>
</template>
<style scoped>
.inbox-filters,.request-meta,.request-detail {display:flex;flex-wrap:wrap;align-items:center;gap:10px}
.inbox-filters {margin-bottom:14px}
.inbox-filters .el-input {width:280px}
.inbox-filters .el-select {width:174px}
.request {padding:19px 4px;border-top:1px solid var(--line);overflow-wrap:anywhere}
.request-meta,.request small {font-size:13px;color:var(--muted)}
.request-detail {justify-content:space-between;margin-top:10px}
.review-line{margin-bottom:10px}
.request-text {min-width:0;flex:1}
.request-text p,.request-text small {margin-top:5px;display:block}
.request-text .why {white-space:pre-line;color:#526787}
.state {color:#445575;background:#eef3f8;padding:4px 10px;border-radius:6px;font-weight:600}
.PENDING {background:#fff3dc;color:#9b5512}
.APPROVED {background:#e5f0ff;color:var(--primary)}
.ISSUED {background:#dbf6ee;color:var(--green)}
.request .minus {color:var(--error)}
@media(max-width:680px){
 .request-text,.inbox-filters .el-input {flex:none;width:100%}
 .request-meta {font-size:12px;gap:6px}
 .inbox-filters .el-select {flex:1}
}
</style>
