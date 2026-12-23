<script setup>
import { computed,ref } from 'vue'
import { api,report } from '../api/client.js'
import { Plus, Delete, Box } from '@element-plus/icons-vue'
import { planAllocations } from '../allocation.js'

const props=defineProps({base:String,items:Array})
const emit=defineEmits(['saved'])
const visible=ref(false),busy=ref(false),picks=ref([]),selection=ref([])
const byId=computed(()=>new Map(props.items.filter(i=>i.active).map(i=>[i.id,i])))
const total=computed(()=>selection.value.reduce((sum,r)=>sum+r.quantity,0))
const remaining=computed(()=>total.value-picks.value.reduce((n,p)=>n+Number(p.quantity||0),0))
const valid=computed(()=>!remaining.value && picks.value.every(p=>Number.isSafeInteger(p.quantity) && p.quantity>0 &&
  p.quantity<=99999999 && p.quantity<=byId.value.get(p.itemId)?.available) &&
  new Set(picks.value.map(p=>p.itemId)).size===picks.value.length)
const preview=computed(()=>valid.value ? planAllocations(selection.value,picks.value) : [])
const toEnable=computed(()=>picks.value.map(p=>byId.value.get(p.itemId)).filter(i=>i && !i.for_prize))
const showAll=ref(false)
function addLine() {
  picks.value.push({itemId:null,quantity:Math.max(1,remaining.value)})
}
function open(records) {
  selection.value=[...records].sort((a,b)=>a.id-b.id)
  picks.value=[]
  showAll.value=false
  addLine()
  visible.value=true
}
function choose(line){
  const max=byId.value.get(line.itemId)?.available
  if(max && line.quantity>max) line.quantity=max
}
async function submit(){
  if(!valid.value || busy.value) return
  busy.value=true
  try {
    const summary=picks.value.map(p=>byId.value.get(p.itemId).name+' × '+p.quantity).join('、')
    const enable=toEnable.value.length?' 将同时为 '+toEnable.value.length+' 种日常物品开启“可作奖品”。':''
    await ElMessageBox.confirm('为 '+selection.value.length+' 人预留 '+total.value+' 份，分配为 '+summary+'。'+enable+
      '确认后将生成正式中奖记录。','核对分配方案',{confirmButtonText:'确认并预留',cancelButtonText:'返回修改',type:'warning'})
    const picksForApi=picks.value.map(({itemId,quantity})=>{
      const i=byId.value.get(itemId)
      return {itemId,quantity,revision:i.revision,enablePrize:!i.for_prize}
    })
    const {data}=await api.post(props.base+'/allocate',{ids:selection.value.map(r=>r.id),picks:picksForApi})
    visible.value=false
    ElMessage.success('已分配并预留 '+data.allocated+' 份')
    emit('saved')
  } catch(e) { report(e) } finally {busy.value=false}
}
defineExpose({open})
</script>
<template>
  <el-dialog v-model="visible" class="allocation-modal" width="650px" title="分配库存" :close-on-click-modal="false" :close-on-press-escape="!busy" :show-close="!busy">
    <div v-if="selection.length" class="allocation">
      <div class="allocation-head">
        <Box/><div><b>{{selection[0].prize_name}}</b><span>{{selection.length===1?selection[0].employee_name+' · '+selection[0].employee_no:selection.length+' 人'}}，共 {{total}} 份</span></div>
        <strong :class="{minus:remaining<0}">{{remaining<0?'超出 '+(-remaining)+' 份':remaining?'还差 '+remaining+' 份':valid?'数量已配齐':'待选款式'}}</strong>
      </div>
      <p class="hint">选择实际发放的物品。按待分配名单顺序分配，每份对应 1 个库存单位。一次可搭配多种款式。</p>
      <div v-for="(p,index) in picks" :key="index" class="pick">
        <label>实物款式 {{index+1}}
          <el-select v-model="p.itemId" filterable popper-class="allocation-options" placeholder="搜索物品名称或编码" :disabled="busy" @change="choose(p)" :aria-label="'实物款式 '+(index+1)">
            <el-option v-for="i in byId.values()" :key="i.id" :value="i.id" :disabled="!i.available || picks.some(other=>other!==p && other.itemId===i.id)"
              :label="i.name+' · '+i.sku+' · 可用 '+i.available+' '+i.unit">
              <span>{{i.name}}</span><small>{{i.sku}} · 可用 {{i.available}} {{i.unit}}</small>
            </el-option>
          </el-select>
        </label>
        <label>分配数量
          <el-input-number v-model="p.quantity" :disabled="busy" :min="1" :max="99999999" :precision="0" controls-position="right" :aria-label="'分配数量 '+(index+1)"/>
        </label>
        <button aria-label="移除款式" :disabled="busy || picks.length===1" class="icon-btn" @click="picks.splice(index,1)"><Delete/></button>
        <small v-if="p.itemId && byId.has(p.itemId)" class="picked-info">{{byId.get(p.itemId).name}} · 可用 {{byId.get(p.itemId).available}} {{byId.get(p.itemId).unit}}</small>
        <small v-if="p.itemId && p.quantity>byId.get(p.itemId)?.available" class="minus">可用库存不足，请减少数量或增加其他款式。</small>
      </div>
      <button class="add-pick" :disabled="busy || picks.length>=Math.min(30,total)" @click="addLine"><Plus/>增加款式</button>
      <p v-if="toEnable.length" class="prize-change">确认后将开启“可作奖品”<br>{{toEnable.map(i=>i.name).join('、')}}</p>
      <details v-if="valid" class="plan" :open="showAll" @toggle="showAll=$event.target.open">
        <summary>查看分配明细（{{selection.length}} 人）</summary>
        <div class="plan-list">
          <div v-for="line in preview" :key="line.key"><span>{{line.row.employee_name}} · {{line.row.employee_no}}<small v-if="line.row.department">{{line.row.department}}</small></span>
            <span>{{byId.get(line.itemId)?.name}} × {{line.quantity}}</span></div>
        </div>
      </details>
    </div>
    <template #footer>
      <el-button :disabled="busy" @click="visible=false">取消</el-button>
      <el-button type="primary" :loading="busy" :disabled="!valid" @click="submit">核对并预留</el-button>
    </template>
  </el-dialog>
</template>
<style scoped>
.allocation {overflow-wrap:anywhere}
.allocation-head {display:flex;align-items:center;flex-wrap:wrap;gap:10px 12px;background:#edf5ff;border-radius:12px;margin:0 0 14px;padding:14px 16px;color:#1743a1}
.allocation-head svg {width:27px;height:27px}
.allocation-head div {flex:1;min-width:140px}
.allocation-head b,.allocation-head span {display:block}
.allocation-head b {font-size:16px}
.allocation-head span {margin-top:3px;color:#456080}
.pick {display:grid;grid-template-columns:minmax(0,1fr) 128px 36px;gap:8px 10px;align-items:end;margin-bottom:12px}
.pick label {display:flex;min-width:0;flex-direction:column;gap:6px;color:#304160;font-size:13px}
.pick small {grid-column:1/-1;font-size:13px}
.picked-info {display:none;color:#3b5c85}
.add-pick {display:inline-flex;align-items:center;gap:6px;color:var(--primary);font-weight:500;padding:4px 0}
.add-pick svg {width:16px}
.prize-change {margin-top:10px;padding:9px 13px;background:#fff7e9;border-radius:8px;color:#915212;font-size:13px;line-height:1.7}
.plan {margin-top:14px;font-size:13px}
.plan summary {cursor:pointer;color:var(--primary);padding:4px 0}
.plan-list {max-height:210px;overflow:auto}
.plan-list div {display:flex;gap:6px;justify-content:space-between;border-bottom:1px solid var(--line);padding:8px 0}
.plan-list span:first-child {min-width:0;overflow-wrap:anywhere}
.plan-list small {display:block;font-size:12px;margin-top:3px;color:var(--muted)}
.plan-list span+span {text-align:right}
@media(max-width:530px){
  .picked-info {display:block}
  .pick {grid-template-columns:minmax(0,1fr) 36px;background:#f6f9ff;padding:12px;border-radius:10px}
  .pick label:first-child {grid-column:1/-1}
  .plan-list div {flex-direction:column}
  .plan-list span+span {text-align:left}
}
</style>
<style>
.allocation-options .el-select-dropdown__item {height:auto;line-height:1.5;white-space:normal;padding:7px 26px 7px 14px;overflow-wrap:anywhere}
.allocation-options small {display:block;font-size:12px;color:var(--muted)}
.allocation-modal.el-dialog {margin:clamp(14px,5vh,55px) auto;max-height:90dvh;display:flex;flex-direction:column}
.allocation-modal .el-dialog__body {overflow-y:auto;min-height:0;padding:1px 4px 1px 0}
.allocation-modal .el-dialog__footer {flex-wrap:wrap}
@media(max-width:530px) {
  .allocation-modal.el-dialog {margin:12px auto;max-height:calc(100dvh - 24px)}
  .allocation-modal .el-dialog__footer {gap:8px}
}
</style>
