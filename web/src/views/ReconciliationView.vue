<script setup>
import {computed,inject,onMounted,onBeforeUnmount,ref,watch} from 'vue'
import {Download,Refresh} from '@element-plus/icons-vue'
import {api,report} from '../api/client.js'
import {exportAudit} from '../api/reconciliationBook.js'
import {when} from '../domain.js'
import {reconcile} from '../reconciliation.js'

const {selected:event}=inject('events')
const snapshot=ref(null),loading=ref(false),saving=ref(false),tab=ref('items'),page=ref(1)
const result=computed(()=>snapshot.value && reconcile(snapshot.value))
const tabs={items:'奖品对账',issues:'账目异常',checks:'名单检查',pending:'待分配'}
const lists=computed(()=>({...result.value,pending:snapshot.value.roster.pending}))
const lines=computed(()=>lists.value[tab.value].slice((page.value-1)*30,page.value*30))
watch(tab,()=>{page.value=1})
let generation=0
async function load(){
  if(!event.value) return
  const current=++generation
  loading.value=true
  snapshot.value=null
  try{
    const {data}=await api.get('/activities/'+event.value.id+'/reconciliation')
    if(current!==generation) return
    snapshot.value=data
    page.value=1
    tab.value=result.value.issues.length?'issues':result.value.checks.length?'checks':'items'
  }catch(e){if(current===generation) report(e)}
  finally{if(current===generation) loading.value=false}
}
async function save(){
  saving.value=true
  try{await exportAudit(snapshot.value,result.value)}catch(e){report(e)}finally{saving.value=false}
}
onMounted(load)
onBeforeUnmount(()=>{generation++})
</script>
<template>
  <section class="audit">
    <div class="page-heading">
      <h1>自动对账中心</h1>
      <div v-if="event" class="actions">
        <el-button :icon="Refresh" :loading="loading" @click="load">重新核对</el-button>
        <el-button type="primary" :icon="Download" :loading="saving" :disabled="!result" @click="save">导出对账表</el-button>
      </div>
    </div>
    <div v-if="!event" class="panel no-results">请先选择活动</div>
    <div v-else-if="!result" class="panel no-results" role="status">{{loading?'正在核对名单与库存…':'未能获取对账数据，请重新核对。'}}</div>
    <template v-else>
      <div class="panel summary">
        <div class="heading">
          <strong :class="{warn:result.issues.length || result.checks.length || result.pending}" role="status">
            {{result.issues.length?'账目有 '+result.issues.length+' 项差异':result.assigned?'核销与库存相符':'暂无正式奖品'}}
            <span v-if="result.checks.length"> · {{result.checks.length}} 项名单提醒</span>
            <span v-if="result.pending"> · {{result.pending}} 件待分配</span>
          </strong>
          <small>核对时间 {{when(snapshot.asOf)}}</small>
        </div>
        <div class="metrics">
          <div v-for="(label,key) in {assigned:'应发',claimed:'已领',waiting:'待领',issued:'净出库',held:'本场预留'}" :key="key">
            {{label}}<b>{{result[key]}} <small>件</small></b>
          </div>
        </div>
        <div class="people">
          <strong>{{result.people}} 个工号</strong><span>全部领完 {{result.counts.complete}}</span>
          <span>部分已领 {{result.counts.partial}}</span><span>全部未领 {{result.counts.waiting}}</span>
          <span>仅剩待分配 {{result.counts.pending}}</span>
          <strong v-if="result.counts.conflict" class="warn">姓名冲突 {{result.counts.conflict}}</strong>
        </div>
      </div>
      <div class="panel detail">
        <nav aria-label="对账明细">
          <button v-for="(label,key) in tabs" :key="key" :aria-pressed="key===tab" @click="tab=key">
            {{label}} <b>{{lists[key].length}}</b>
          </button>
        </nav>
        <p class="hint">按本场实物记录核对。净出库已扣除冲正，待分配不计入应发。{{snapshot.status==='ENDED'?'活动已结束，应预留为零。':''}}历史导入缺少出库凭证时请人工复核。</p>
        <div v-if="!lines.length" class="no-results">暂无{{tabs[tab]}}记录</div>
        <div v-else-if="tab==='items'" class="table-wrap">
          <table class="simple-table mobile-rows">
            <thead><tr><th>奖品</th><th>应发</th><th>已领</th><th>待领</th><th>净出库</th><th>实际 / 应预留</th><th>数量核对</th></tr></thead>
            <tbody><tr v-for="i in lines" :key="i.name">
              <td><router-link :to="{path:'/admin/ledger',query:{search:i.name}}">{{i.name}}</router-link></td>
              <td data-label="应发">{{i.assigned}}</td><td data-label="已领">{{i.claimed}}</td>
              <td data-label="待领">{{i.waiting}}</td><td data-label="净出库">{{i.issued}}</td>
              <td data-label="实际 / 应预留">{{i.held}} / {{i.expected}}</td>
              <td data-label="数量核对" :class="{warn:i.errors.length}">{{i.errors.join('、')||'相符'}}</td>
            </tr></tbody>
          </table>
        </div>
        <template v-else>
        <div v-for="(i,n) in lines" :key="n" class="entry">
          <div><strong>{{i.issue || i.prize_name+' × '+i.quantity}}</strong>
            <p>{{[i.name||i.employee_name,i.no||i.employee_no,i.prize,i.record && '记录 #'+i.record].filter(Boolean).join(' · ')}}</p>
          </div>
          <router-link v-if="i.no || i.employee_no" :to="{path:'/admin/winners',query:{employee:i.no||i.employee_no}}">查看名单</router-link>
          <router-link v-if="i.movement || i.prize" :to="{path:'/admin/ledger',query:{search:i.movement||i.prize}}">查看流水{{i.movement?' #'+i.movement:''}}</router-link>
        </div>
        </template>
        <el-pagination v-if="lists[tab].length>30" v-model:current-page="page" :page-size="30" :total="lists[tab].length" :pager-count="5" layout="prev,pager,next"/>
      </div>
    </template>
  </section>
</template>
<style scoped>
.audit{min-width:0;overflow-wrap:anywhere}
.summary,.detail{padding:22px;margin-bottom:18px}
.heading,.people,.entry,nav{display:flex;flex-wrap:wrap;gap:10px 20px;align-items:center}
.heading{justify-content:space-between;color:var(--green);font-size:17px}
small,.metrics,.people,.entry p{color:var(--muted);font-size:14px}
.metrics{display:grid;grid-template-columns:repeat(5,1fr);gap:18px;margin:24px 0}
.metrics b{display:block;font-size:28px;color:var(--navy);margin-top:4px}
.metrics small{font-weight:400}
.people,.entry{border-top:1px solid var(--line);padding-top:16px}
.people strong{color:var(--navy)}
.audit .warn{color:#a34908}
nav button{background:none;border:none;padding:8px 12px;cursor:pointer;color:var(--muted);border-radius:8px;font:inherit;font-weight:600}
nav button[aria-pressed=true]{background:var(--red-soft);color:var(--primary)}
.entry{padding:15px 0}.entry div{flex:1 1 280px}.entry p{margin:5px 0 0}
.audit a{color:var(--primary)}
@media(max-width:700px){
  .summary,.detail{padding:15px}.metrics{grid-template-columns:repeat(3,1fr);gap:14px 8px;margin:18px 0}
  .metrics b{font-size:23px}nav{display:grid;grid-template-columns:1fr 1fr;gap:4px}
  nav button{font-size:14px;padding:9px 4px}.people{gap:8px 14px}
}
</style>
