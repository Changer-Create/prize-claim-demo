<script setup>
import { computed, ref, nextTick, reactive } from 'vue'
import { ArrowDown, ArrowUp, Delete, MagicStick, Plus } from '@element-plus/icons-vue'
import { api, errorMessage, NetworkError } from '../api/client.js'
import { fmt, kinds, inbound, outbound } from '../domain.js'
import { recognizeInventory } from '../recognizeInventory.js'
import { checkBatch, inventoryPrompt, isBlank, maxLines, newLine } from '../inventoryBatch.js'

const props=defineProps({items:{type:Array,required:true}})
const emit=defineEmits(['saved'])
const visible=ref(false),busy=ref(false),review=ref(false),uncertain=ref(false)
const stale=ref(false)
const mode=ref('NEW'),text=ref(''),rows=ref([]),stock=ref([]),feedback=ref(''),error=ref(''),attempted=ref(false)
const common=reactive({kind:'',party:'',note:''})
const create=computed(()=>mode.value==='NEW')
const incoming=computed(()=>mode.value==='IN')
const action=computed(()=>create.value?'建档':incoming.value?'入库':'出库')
const partyLabel=computed(()=>incoming.value?'来源 / 供应方':'去向 / 领用人')
const prompt=computed(()=>inventoryPrompt(mode.value,common.kind))
const categories=computed(()=>[...new Set(stock.value.map(i=>i.category).filter(Boolean))].sort())
const active=computed(()=>stock.value.filter(i=>i.active))
const check=computed(()=>checkBatch({mode:mode.value,rows:rows.value,items:create.value?props.items:stock.value,...common}))
const page=ref(1),pageSize=12
const lines=computed(()=>check.value.lines.slice((page.value-1)*pageSize,page.value*pageSize))
const panel=ref()
let serial=0,requestId='',lastBody=''
function draft(init={}){
  const r=newLine(mode.value,init)
  return {...r,key:++serial,more:Boolean(r.sku||r.category||r.threshold||r.note||r.party||r.for_prize)}
}
function open(value,selection=[]){
  mode.value=value
  // Keep quantities and versions paired until the operator explicitly refreshes.
  stock.value=props.items.map(i=>({...i}))
  Object.assign(common,{kind:value==='IN'?'PURCHASE':value==='OUT'?'USE':'',party:'',note:''})
  rows.value=selection.length?selection.map(i=>draft({itemId:i.id})):[draft()]
  page.value=1
  text.value=feedback.value=error.value=lastBody=requestId=''
  review.value=attempted.value=uncertain.value=stale.value=false
  visible.value=true
}
function options(row){
  if(!row.candidates.length||row.itemId)return active.value
  const ids=new Set(row.candidates)
  return [...active.value.filter(i=>ids.has(i.id)),...active.value.filter(i=>!ids.has(i.id))]
}
function selected(row){
  row.unitConfirmed=false
}
function jump(n){
  page.value=Math.ceil(n/pageSize)
  nextTick(()=>panel.value?.querySelector('[data-line="'+n+'"]')?.scrollIntoView({behavior:'instant',block:'nearest'}))
}
function add(){
  if(rows.value.length>=maxLines)return
  rows.value.push(draft())
  jump(rows.value.length)
}
function remove(n){
  rows.value.splice(n-1,1)
  if(!rows.value.length)rows.value.push(draft())
  page.value=Math.min(page.value,Math.ceil(rows.value.length/pageSize))
  feedback.value=error.value=''
}
function recognize(){
  error.value=feedback.value=''
  try{
    const parsed=recognizeInventory(text.value,{mode:mode.value,items:stock.value})
    const keep=rows.value.filter(r=>!isBlank(r,mode.value))
    const inserted=parsed.rows.map(r=>draft(r))
    // Fill a pre-selected blank line once; never overwrite a manually-entered quantity.
    const replacements=new Map(),extra=[]
    for(const r of inserted){
      const index=!create.value&&r.itemId?keep.findIndex((x,i)=>!replacements.has(i)&&x.itemId===r.itemId&&x.quantity==null&&!x.raw&&!x.note&&!x.party):-1
      if(index>=0)replacements.set(index,r)
      else extra.push(r)
    }
    if(keep.length+extra.length>maxLines)throw Error('物品超过 '+maxLines+' 行，请分批登记')
    if(!create.value){
      if(keep.some(r=>r.raw||r.quantity!=null)&&parsed.kind&&common.kind!==parsed.kind)
        throw Error('与清单中的操作类型不同，请分批登记')
      if(parsed.kind)common.kind=parsed.kind
      for(const k of ['party','note']){
        if(!parsed[k])continue
        if(!common[k]&&!keep.some(r=>r.raw||r.quantity!=null))common[k]=parsed[k]
        else for(const row of inserted)if(!row[k]){row[k]=parsed[k];row.more=true}
      }
    }
    rows.value=keep.map((r,i)=>replacements.get(i)||r).concat(extra)
    const missing=inserted.filter(r=>r.quantity==null||(!create.value&&!r.itemId)).length
    feedback.value='已识别 '+inserted.length+' 行'+(missing?'，其中 '+missing+' 行待补充':'，请核对下方明细')
    text.value=''
    jump(replacements.size?[...replacements.keys()][0]+1:keep.length+1)
  }catch(e){error.value=e.message}
}

function preview(){
  attempted.value=true
  error.value=''
  if(text.value.trim()){error.value='还有未识别的文字，请先识别或清空输入框';return}
  if(check.value.error){error.value=check.value.error;return}
  const first=check.value.invalid[0]
  if(first){
    if(first.extraInvalid)first.row.more=true
    error.value='第 '+first.number+' 行 · '+first.errors[0]
    jump(first.number)
    return
  }
  page.value=1
  review.value=true
  nextTick(()=>panel.value?.scrollTo(0,0))
}
function back(){
  review.value=false
  error.value=''
  stale.value=false
}
async function refresh(){
  if(busy.value||!stale.value||uncertain.value)return
  busy.value=true
  try{
    const {data}=await api.get('/inventory/overview')
    const previous=new Map(stock.value.map(i=>[i.id,i]))
    stock.value=data.items
    const changed=stock.value.filter(i=>previous.get(i.id)?.revision!==i.revision)
    const touched=new Set(changed.map(i=>i.id))
    for(const row of rows.value)if(touched.has(row.itemId))row.unitConfirmed=false
    back()
    feedback.value='库存已刷新，已保留明细，请重新核对可用数量。'
    const first=check.value.lines.find(l=>l.errors.length||touched.has(l.row.itemId))
    jump(first?.number||1)
  }catch(e){
    error.value='刷新失败，清单已保留。'+errorMessage(e)
  }finally{busy.value=false}
}
async function submit(){
  if(busy.value||stale.value||!review.value||check.value.invalid.length||check.value.error)return
  const count=rows.value.length
  const path=create.value?(count>1?'/inventory/import':'/inventory/items'):'/inventory/movements'
  const payload=count>1?check.value.payload:{...check.value.payload.rows[0],...(!create.value?{kind:common.kind}:{})}
  const fingerprint=JSON.stringify(payload)
  if(lastBody!==fingerprint){lastBody=fingerprint;requestId=crypto.randomUUID()}
  busy.value=true
  error.value=''
  try{
    await api.post(path,{...payload,requestId})
    visible.value=false
    ElMessage.success('已'+action.value+' '+count+' 种物品')
    emit('saved',mode.value)
  }catch(e){
    uncertain.value=e instanceof NetworkError||!e.response||e.response.status>=500
    stale.value=!uncertain.value&&!create.value&&/库存已有变动|已停用|库存已经变化/.test(errorMessage(e))
    error.value=uncertain.value?'未收到确认，请用原单重试，避免重复登记。':errorMessage(e)
  }finally{busy.value=false}
}
defineExpose({open})
</script>

<template>
  <el-dialog v-model="visible" class="inventory-batch" width="920px" destroy-on-close
    :title="review?'核对'+action+'清单':create?'新增物品':'登记'+action"
    :close-on-click-modal="false" :close-on-press-escape="!busy" :show-close="!busy">
    <div ref="panel" class="batch-scroll">
      <template v-if="!review">
        <section class="smart-entry">
          <div class="smart-title"><MagicStick/><strong>智能识别</strong><span>输入一句话或粘贴多行</span></div>
          <div class="smart-line">
            <el-input v-model="text" type="textarea" resize="vertical" :autosize="{minRows:2,maxRows:5}" aria-label="物品描述"
              :placeholder="prompt" @input="feedback=error=''" @keydown.ctrl.enter.prevent="recognize"/>
            <el-button type="primary" :disabled="!text.trim()" @click="recognize">识别并填入</el-button>
          </div>
          <p v-if="feedback" class="smart-status" role="status">{{feedback}}</p>
        </section>
        <div v-if="!create" class="batch-common">
          <label><span class="batch-required">{{action}}类型</span>
            <el-select v-model="common.kind" :aria-label="action+'类型'" aria-required="true">
              <el-option v-for="k in incoming?inbound:outbound" :key="k" :label="kinds[k]" :value="k"/>
            </el-select>
          </label>
          <label><span>{{partyLabel}}</span><el-input v-model="common.party" maxlength="120" :aria-label="partyLabel" placeholder="整批共用"/></label>
          <label><span>备注</span><el-input v-model="common.note" maxlength="500" aria-label="整批备注" placeholder="事由或关联单号"/></label>
          <p class="batch-either batch-required">{{incoming?'来源':'去向'}}和备注至少填一项，可在「更多」中逐行修改。</p>
        </div>
      </template>
      <div class="batch-heading">
        <strong>{{review&&!create?kinds[common.kind]:'物品明细'}} <span>{{rows.length}}</span></strong>
        <el-button v-if="!review" link type="primary" :icon="Plus" :disabled="rows.length>=maxLines" @click="add">添加一行</el-button>
        <span v-else>确认后整批写入库存</span>
      </div>
      <div v-if="!review" class="batch-grid batch-labels" :class="{creating:create}">
        <span>#</span>
        <template v-if="create"><span class="batch-required">物品名称</span><span>规格</span><span class="batch-required">期初数量</span><span class="batch-required">单位</span></template>
        <template v-else><span class="batch-required">物品 / 编码</span><span class="batch-required">{{action}}数量</span><span>当前可用</span><span>{{action}}后可用</span></template>
        <span>操作</span>
      </div>
      <div v-for="{number:n,row:r,item,body,after,errors} in lines" :key="r.key" :data-line="n" class="batch-line">
        <template v-if="review">
          <div class="batch-review">
            <b>{{n}}. {{create?body.name:item.name}}</b>
            <strong>{{create?'期初 ':incoming?'+':'−'}}{{fmt(r.quantity)}} {{create?body.unit:item.unit}}</strong>
            <small v-if="create">{{[body.sku||'自动编码',body.location,body.category,'预警 '+body.threshold,body.for_prize?'可作奖品':'日常使用',body.note].filter(Boolean).join(' · ')}}</small>
            <small v-else>{{item.sku}} · 实存 {{fmt(item.on_hand)}} → {{fmt(after.onHand)}} · 预留 {{fmt(item.reserved)}} · 可用 {{fmt(after.available)}} {{item.unit}} · {{[body.party,body.note].filter(Boolean).join(' · ')}}</small>
          </div>
        </template>
        <template v-else>
          <div class="batch-grid" :class="{creating:create}">
            <span class="line-number">{{n}}</span>
            <template v-if="create">
              <label class="line-name"><span class="batch-required">物品名称</span><el-input v-model="r.name" maxlength="100" aria-required="true" :aria-label="'第'+n+'行物品名称'" placeholder="填写物品名称"/></label>
              <label class="line-spec"><span>规格</span><el-input v-model="r.spec" maxlength="100" :aria-label="'第'+n+'行规格'" placeholder="颜色、尺寸等"/></label>
            </template>
            <label v-else class="line-name">
              <span class="batch-required">物品 / 编码</span>
              <el-select v-model="r.itemId" :aria-label="'第'+n+'行物品'" aria-required="true" filterable clearable
                :placeholder="r.candidates.length>1?'请选择具体款式':'搜索名称或编码'" @change="selected(r)">
                <el-option v-for="opt in options(r)" :key="opt.id" :value="opt.id" :label="opt.name+' · '+opt.sku"/>
              </el-select>
            </label>
            <label class="line-qty">
              <span class="batch-required">{{create?'期初':action}}数量</span>
              <el-input-number v-model="r.quantity" :aria-label="'第'+n+'行数量'" aria-required="true" :controls="false" placeholder="数量" inputmode="numeric" @change="r.unitConfirmed=false"/>
              <em v-if="!create&&item">{{item.unit}}</em>
            </label>
            <template v-if="create">
              <label class="line-unit"><span class="batch-required">单位</span><el-input v-model="r.unit" maxlength="12" aria-required="true" :aria-label="'第'+n+'行单位'" placeholder="件"/></label>
            </template>
            <template v-else>
              <div class="line-stock"><span>当前可用</span>{{item?fmt(item.available):'—'}}</div>
              <div class="line-stock" :class="after?.available<0?'minus':'next'"><span>{{action}}后可用</span>{{after?fmt(after.available):'—'}}</div>
            </template>
            <div class="line-actions">
              <el-button link type="primary" :aria-expanded="r.more" :aria-label="'第'+n+'行更多信息'" @click="r.more=!r.more">{{r.more?'收起':'更多'}}<component :is="r.more?ArrowUp:ArrowDown"/></el-button>
              <el-button link class="line-delete" :aria-label="'删除第'+n+'行'" :icon="Delete" @click="remove(n)"/>
            </div>
          </div>
          <div v-if="r.more" class="batch-extra" :class="{creating:create}">
            <template v-if="create">
              <label><span>物品编码</span><el-input v-model="r.sku" maxlength="40" placeholder="留空自动生成"/></label>
              <label><span>分类</span><el-select v-model="r.category" filterable allow-create clearable default-first-option placeholder="选择或输入分类">
                <el-option v-for="cat in categories" :key="cat" :value="cat" :label="cat"/>
              </el-select></label>
              <label><span class="batch-required">低库存预警值</span><el-input-number v-model="r.threshold" :aria-label="'第'+n+'行低库存预警值'" aria-required="true" :controls="false" inputmode="numeric"/></label>
              <label><span>可作奖品</span><el-switch v-model="r.for_prize" aria-label="允许活动预留" active-text="允许预留"/></label>
              <label class="line-slot"><span>库位</span><el-input v-model="r.location" maxlength="100" :aria-label="'第'+n+'行库位'" placeholder="选填，库房、货架或柜号"/></label>
            </template>
            <label v-else><span>{{partyLabel}}</span><el-input v-model="r.party" maxlength="120" :placeholder="common.party||'留空使用整批设置'"/></label>
            <label class="line-note"><span>备注</span><el-input v-model="r.note" maxlength="500" :placeholder="create?'补充说明':common.note||'留空使用整批设置'"/></label>
          </div>
          <div v-if="r.raw||item" class="line-source">
            <span v-if="r.raw">原文 · {{r.raw}}</span>
            <span v-if="item">实存 {{fmt(item.on_hand)}} · 预留 {{fmt(item.reserved)}} {{item.unit}}{{item.location?' · '+item.location:''}}</span>
          </div>
          <div v-if="!create&&item&&r.unit&&r.unit!==item.unit" class="line-check">
            <el-checkbox v-model="r.unitConfirmed" aria-required="true"><span class="batch-required">原文为“{{r.unit}}”，已核对数量按“{{item.unit}}”登记</span></el-checkbox>
          </div>
          <p v-if="errors.length&&(attempted||r.raw||r.itemId||r.name)" class="line-errors">{{errors.join('；')}}</p>
        </template>
      </div>
      <el-pagination v-if="rows.length>pageSize" v-model:current-page="page" :page-size="pageSize" :total="rows.length" layout="prev, pager, next" :pager-count="5" size="small"/>
      <p v-if="create&&!review" class="batch-hint">规格会附在名称后，区分不同款式。期初数量按实际结存填写。</p>
    </div>
    <template #footer>
      <div v-if="error" class="batch-error" role="alert">{{error}}</div>
      <div class="batch-bottom">
        <div class="batch-sum"><strong>共 {{rows.length}} 行</strong><span>{{check.summary}}</span></div>
        <div class="batch-buttons">
          <el-button :disabled="busy" @click="review&&!uncertain?back():visible=false">{{review&&!uncertain?'返回修改':'关闭'}}</el-button>
          <el-button v-if="stale" type="primary" :loading="busy" @click="refresh">刷新并核对</el-button>
          <el-button v-else-if="review" type="primary" :loading="busy" @click="submit">{{uncertain?'原单重试':'确认'+action}}</el-button>
          <el-button v-else type="primary" @click="preview">核对{{action}}</el-button>
        </div>
      </div>
    </template>
  </el-dialog>
</template>
<style>
.el-dialog.inventory-batch {margin:clamp(12px,5vh,54px) auto;padding:0;display:flex;flex-direction:column;max-height:90dvh}
.inventory-batch .el-dialog__header {padding:22px 26px 16px}
.inventory-batch .el-dialog__body {min-height:0;display:flex}
.inventory-batch .el-dialog__footer {display:block;padding:16px 26px 20px;border-top:1px solid var(--line);text-align:left}
.inventory-batch .batch-scroll {padding:0 26px 12px;width:100%;overflow:auto;overscroll-behavior:contain;scrollbar-width:thin}
.inventory-batch .smart-entry {background:linear-gradient(105deg,#eef6ff,#edf3ff);border:1px solid #dce9ff;border-radius:14px;padding:15px 16px}
.inventory-batch .smart-title,.inventory-batch .smart-line,.batch-heading,.batch-buttons,.batch-bottom,.batch-sum,.line-actions {display:flex;align-items:center;gap:10px}
.inventory-batch .smart-title {color:#144dbc;gap:7px;margin-bottom:10px}
.inventory-batch .smart-title svg {width:19px;height:19px}
.inventory-batch .smart-title span,.batch-heading>span {color:#566e8d;font-size:13px;font-weight:400}
.inventory-batch .smart-line .el-textarea__inner::placeholder {color:#6b7280;opacity:1}
.inventory-batch .smart-line .el-button {height:54px;padding-inline:20px}
.inventory-batch .smart-status {margin:9px 0 0;color:#1653b3;font-size:13px}
.batch-common,.batch-extra {display:grid;grid-template-columns:minmax(0,.8fr) repeat(2,minmax(0,1fr));gap:12px;margin-top:16px}
.inventory-batch .batch-required::before {content:"*";color:var(--error);font-weight:700;margin-right:4px}
.batch-either {grid-column:1/-1;color:var(--muted);font-size:13px;line-height:1.5;margin:0}
.inventory-batch label,.batch-grid>* {min-width:0}
.batch-common label>span:first-child,.batch-extra label>span:first-child {display:block;font-size:13px;margin-bottom:6px}
.batch-heading,.batch-bottom {justify-content:space-between;color:var(--navy)}
.batch-heading {margin:18px 0 10px;min-height:26px}
.batch-heading strong {font-size:15px}
.batch-heading strong span {display:inline-block;color:var(--primary);background:#eaf2ff;font-size:12px;padding:1px 7px;border-radius:8px;vertical-align:2px}
.batch-grid {display:grid;align-items:center;gap:10px;grid-template-columns:24px minmax(200px,1fr) 122px 100px 100px 94px}
.batch-grid.creating {grid-template-columns:24px minmax(160px,1.45fr) minmax(126px,1fr) 112px 88px 94px}
.batch-grid label>span:first-child,.line-stock span {display:none}
.batch-labels {background:#f1f5fc;color:#456181;border-radius:9px;font-size:13px;padding:10px 8px}
.line-number,.batch-labels span:first-child {color:var(--muted);text-align:center}
.batch-labels span:last-child {text-align:center}
.batch-line {border-bottom:1px solid var(--line);padding:13px 8px}
.batch-line:last-of-type {border-bottom:0}
.batch-grid .line-qty {display:flex;align-items:center;gap:5px}
.line-qty em {font-style:normal;font-size:13px;overflow-wrap:anywhere;max-width:40%}
.line-stock {font-weight:600}
.line-stock.next {color:#0955cc}
.batch-grid .line-actions {justify-content:space-between;gap:4px}
.line-actions .el-button svg {width:14px;height:14px;margin-left:3px}
.line-actions .line-delete svg {width:16px;height:16px;margin:0}
.line-actions .line-delete {color:#6a819e}
.line-actions .line-delete:hover {color:var(--error)}
.batch-extra,.line-source,.line-errors,.line-check {margin-left:34px}
.batch-extra {grid-template-columns:repeat(2,minmax(0,1fr));padding:12px 14px;background:#f6f9fe;border-radius:10px;margin-top:10px}
.batch-extra.creating {grid-template-columns:1fr 1fr .75fr .85fr}
.batch-extra.creating .line-slot,.batch-extra.creating .line-note {grid-column:span 2}
.line-source,.line-errors,.batch-hint,.batch-error,.batch-review small {font-size:13px;line-height:1.6;color:var(--muted);overflow-wrap:anywhere}
.line-source {display:flex;gap:4px 18px;flex-wrap:wrap;margin-top:8px}
.line-check .el-checkbox {white-space:normal;height:auto;min-height:34px;margin:4px 0 0}
.line-errors {margin-top:6px;color:#b7530b}
.batch-error {margin:0 0 12px;color:#b32f36}
.batch-hint {margin:14px 0 4px}
.batch-sum {flex-wrap:wrap;gap:5px 14px;font-size:14px}
.batch-sum span {color:var(--primary);font-weight:600;overflow-wrap:anywhere}
.batch-buttons {flex:none}
.batch-review {display:grid;grid-template-columns:minmax(0,1fr) auto;gap:5px 15px;overflow-wrap:anywhere}
.batch-review small {grid-column:1/-1}
.batch-review strong {color:#0e54dc}
@media(max-width:855px){
  .batch-grid,.batch-grid.creating {grid-template-columns:repeat(6,minmax(0,1fr));gap:10px 9px}
  .batch-grid.batch-labels {display:none}
  .batch-grid .line-number {grid-row:1;grid-column:1/3;text-align:left;color:#486381}
  .line-number:before {content:"第 "}
  .line-number:after {content:" 行"}
  .batch-grid .line-actions {grid-row:1;grid-column:3/-1;justify-content:flex-end;gap:12px}
  .batch-grid label>span:first-child,.line-stock span {display:block;color:#59728e;font-weight:400;font-size:12px;margin-bottom:4px}
  .batch-grid label,.line-stock {grid-column:span 2}
  .batch-grid .line-name {grid-column:1/-1}
  .batch-grid.creating label {grid-column:span 3}
  .batch-grid .line-qty {display:block;position:relative}
  .line-qty:has(em) .el-input-number {width:calc(100% - 23px)}
  .line-qty em {margin-left:4px}
  .line-stock {align-self:start;line-height:18px}
  .line-stock span {margin-bottom:11px}
  .batch-extra,.batch-extra.creating {grid-template-columns:repeat(2,minmax(0,1fr));padding:10px}
  .batch-extra,.line-source,.line-errors,.line-check {margin-left:0}
  .batch-line {padding-inline:0}
  .batch-heading {margin-bottom:0}
}
@media(max-width:620px){
  .el-dialog.inventory-batch {margin:10px auto;max-height:calc(100dvh - 20px)}
  .inventory-batch .el-dialog__header {padding:16px 15px 12px}
  .inventory-batch .el-dialog__footer {padding:12px 15px 14px}
  .inventory-batch .batch-scroll {padding:0 15px 10px}
  .inventory-batch .smart-entry {padding:11px}
  .inventory-batch .smart-title {flex-wrap:wrap;gap:4px}
  .inventory-batch .smart-title span {font-size:12px}
  .inventory-batch .smart-line,.batch-bottom {flex-direction:column;align-items:stretch;gap:8px}
  .inventory-batch .smart-line .el-button {height:36px}
  .batch-common {grid-template-columns:1fr 1fr;gap:9px;margin-top:13px}
  .batch-common label:last-of-type {grid-column:1/-1}
  .batch-buttons .el-button {flex:1}
  .batch-sum {font-size:13px}
  .batch-extra .line-note {grid-column:1/-1}
}
@media(max-width:360px){
  .inventory-batch .smart-line .el-textarea__inner {padding-inline:7px}
}
</style>
