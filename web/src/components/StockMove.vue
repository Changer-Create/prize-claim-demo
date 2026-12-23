<script setup>
import { computed, reactive, ref } from 'vue'
import { api, report } from '../api/client.js'
import { kinds, inbound, outbound, projectBalance } from '../domain.js'
const props=defineProps({items:{type:Array,required:true}})
const emit=defineEmits(['saved'])
const visible=ref(false), busy=ref(false), mode=ref('IN')
const fields=reactive({})
const current=computed(()=>props.items.find(i=>i.id===fields.itemId))
const direction=computed(()=>({IN:'入库',OUT:'出库',COUNT:'盘点'}[mode.value]))
const after=computed(()=>current.value ? projectBalance(current.value,mode.value,fields.quantity || 0) : null)
let lastPayload='', key=''
function open(kind,item) {
  mode.value=kind
  lastPayload=''
  Object.assign(fields,{kind:kind==='IN'?'PURCHASE':kind==='OUT'?'USE':'COUNT', itemId:item?.id,
    quantity:kind==='COUNT'?item?.on_hand:1, party:'',note:''})
  visible.value=true
}
function selected(id){
  if (mode.value==='COUNT') fields.quantity=props.items.find(i=>i.id===id)?.on_hand
}
async function submit(){
  if(busy.value) return
  if(!current.value) return ElMessage.warning('请选择物品')
  if(!Number.isSafeInteger(fields.quantity) || fields.quantity<(mode.value==='COUNT'?0:1) || fields.quantity>(mode.value==='COUNT'?1000000000:100000000)) return ElMessage.warning('请填写有效的整数数量')
  if(after.value.available<0) return ElMessage.warning('可用库存不足，不能动用活动预留')
  if(!fields.note.trim() && (!fields.party.trim() || mode.value==='COUNT')) return ElMessage.warning('请补充来源、去向或说明')
  const body={...fields,revision:current.value.revision}
  const payload=JSON.stringify(body)
  if(lastPayload!==payload){key=crypto.randomUUID();lastPayload=payload}
  busy.value=true
  try {
    await ElMessageBox.confirm(current.value.name+' · '+kinds[fields.kind]+'，实存从 '+current.value.on_hand+' 变为 '+after.value.onHand+' '+current.value.unit+'。','核对数量',{confirmButtonText:'确认'+direction.value,cancelButtonText:'返回修改'})
    const {data}=await api.post('/inventory/movements',{...body,requestId:key})
    visible.value=false
    ElMessage.success(direction.value+'完成，结存 '+data.balance+' '+data.unit)
    emit('saved')
  } catch(e) {report(e)} finally {busy.value=false}
}
defineExpose({open})
</script>
<template>
  <el-dialog v-model="visible" :title="'登记'+direction" width="510px" :close-on-click-modal="false" :close-on-press-escape="!busy" :show-close="!busy" destroy-on-close>
    <el-form label-position="top" @submit.prevent="submit">
      <el-form-item label="物品" required>
        <el-select v-model="fields.itemId" filterable placeholder="搜索物品名称或编码" @change="selected">
          <el-option v-for="i in items" :key="i.id" :label="i.name+' · '+i.sku" :value="i.id"/>
        </el-select>
      </el-form-item>
      <div v-if="current" class="balance-bar"><span>实存 <b>{{current.on_hand}}</b></span><span>活动预留 <b>{{current.reserved}}</b></span><span>可用 <b>{{current.available}} {{current.unit}}</b></span></div>
      <div :class="{'form-row':mode!=='COUNT'}">
        <el-form-item v-if="mode!=='COUNT'" label="类型" required>
          <el-select v-model="fields.kind"><el-option v-for="kind in mode==='IN'?inbound:outbound" :key="kind" :label="kinds[kind]" :value="kind"/></el-select>
        </el-form-item>
        <el-form-item :label="mode==='COUNT'?'实盘总数（包括预留）':direction+'数量'" required>
          <el-input-number v-model="fields.quantity" inputmode="numeric" controls-position="right"/>
        </el-form-item>
      </div>
      <el-form-item v-if="mode!=='COUNT'" :label="mode==='IN'?'来源 / 供应方':'去向 / 领用人'"><el-input v-model="fields.party" maxlength="120" placeholder="填写部门、人员或单位"/></el-form-item>
      <el-form-item :label="mode==='COUNT'?'盘点说明':'备注'" :required="mode==='COUNT'"><el-input v-model="fields.note" type="textarea" :rows="2" maxlength="500" show-word-limit placeholder="补充事由或关联单号"/></el-form-item>
      <div v-if="after" class="forecast" :class="{negative:after.available<0}">
        {{after.available<0?'库存不足，不能动用活动预留':direction+'后实存 '+after.onHand+'，可用 '+after.available+' '+current.unit}}
      </div>
    </el-form>
    <template #footer><el-button :disabled="busy" @click="visible=false">取消</el-button><el-button type="primary" :disabled="!current || after?.available<0" :loading="busy" @click="submit">核对{{direction}}</el-button></template>
  </el-dialog>
</template>
