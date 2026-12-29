<script setup>
import {computed,ref} from 'vue'
import {api,report} from '../api/client.js'
import { photoKeys } from '../gallery.js'
import { matching } from '../products.js'
import ItemPhoto from './ItemPhoto.vue'
defineProps({images:Object})
const emit=defineEmits(['saved'])
const group=ref(),spec=ref(null),color=ref(null),photo=ref(),listed=ref(),enabled=ref(),busy=ref(false),processing=ref(false)
const styles=computed(()=>[...new Set(group.value.variants.map(i=>i.spec))])
const colors=computed(()=>[...new Set(matching(group.value.variants,{spec:spec.value}).map(i=>i.color))])
const rows=computed(()=>matching(group.value.variants,{spec:spec.value,color:color.value}))
const range=computed(()=>[spec.value===''?'标准款':spec.value,color.value===''?'未标颜色':color.value].filter(Boolean).join(' · ')||'整款')
const keys=computed(()=>new Set(rows.value.map(i=>photoKeys(i).join())))
const changed=computed(()=>[photo,listed,enabled].some(v=>v.value!==undefined))
function scope(style,tint){
  spec.value=style
  color.value=tint
  photo.value=listed.value=enabled.value=undefined
}
defineExpose({open(g){group.value=g;scope(null,null)}})
async function save(){
  if(busy.value||processing.value||!changed.value)return
  busy.value=true
  try{
    const {data}=await api.post('/inventory/shop/configure',{
      rows:rows.value.map(({id,revision})=>({id,revision})),image:photo.value,listed:listed.value,enabled:enabled.value
    })
    ElMessage.success('已更新 '+data.updated+' 个规格')
    group.value=null
    emit('saved')
  }catch(e){
    report(e)
    if(e.response?.status===409)emit('saved')
  }finally{busy.value=false}
}
</script>
<template>
  <el-dialog :model-value="!!group" title="统一设置" width="520px" align-center :close-on-click-modal="false"
    :show-close="!busy&&!processing" :close-on-press-escape="!busy&&!processing" @close="group=null">
    <div v-if="group" class="settings">
      <h3>{{group.title}} · {{group.category}}</h3>
      <div class="options" v-if="styles.some(Boolean)" role="group" aria-label="款式">
        <b>款式</b>
        <button type="button" v-for="v in [null,...styles]" :key="v" :aria-pressed="spec===v"
          :disabled="busy||processing||changed" @click="scope(v,null)">{{v===null?'全部款式':v||'标准款'}}</button>
      </div>
      <div class="options" v-if="colors.some(Boolean)" role="group" aria-label="颜色">
        <b>颜色</b>
        <button type="button" v-for="c in [null,...colors]" :key="c" :aria-pressed="color===c"
          :disabled="busy||processing||changed" @click="scope(spec,c)">{{c===null?'全部颜色':c||'未标颜色'}}</button>
      </div>
      <p>将应用到「{{range}}」的全部 {{rows.length}} 个规格，含筛选隐藏的规格。已上架 {{rows.filter(i=>i.shop_listed).length}} 个。</p>
      <p v-if="keys.size>1">当前各规格图片不同，上传后将统一替换。</p>
      <ItemPhoto v-model="photo" :current="keys.size===1?photoKeys(rows[0]).map(k=>images[k]):[]" :label="group.title+range" :disabled="busy" @processing="processing=$event"/>
      <p v-if="photo!==undefined">保存后将{{photo===null?'移除':'替换'}}所选范围的全部图片，包括已单独设置的图片。</p>
      <p v-else>未更换图片时保留原图。可按款式和颜色配图，同一组合的全部尺码共用。</p>
      <template v-if="!rows[0].private_owner_id">
        <div v-for="(labels,key) in {listed:['橱窗展示','上架','下架'],enabled:['员工申领','允许','暂停']}" :key="key" class="options">
          <b>{{labels[0]}}</b>
          <button v-for="(v,i) in [undefined,true,false]" :key="i" type="button" :disabled="busy"
            :aria-pressed="(key==='listed'?listed:enabled)===v" @click="key==='listed'?listed=v:enabled=v">{{i?labels[i]:'不变'}}</button>
        </div>
      </template>
    </div>
    <template #footer>
      <el-button :disabled="processing||busy" @click="changed?scope(spec,color):group=null">{{changed?'重置修改':'取消'}}</el-button>
      <el-button type="primary" :loading="busy" :disabled="processing||!changed" @click="save">保存{{group?' '+rows.length+' 个规格':''}}</el-button>
    </template>
  </el-dialog>
</template>
<style scoped>
.settings{display:grid;gap:15px;overflow-wrap:anywhere}
.settings p{color:var(--muted);line-height:1.6}
.options{display:flex;align-items:center;flex-wrap:wrap;gap:7px}
.options b{margin-right:6px}
.options button{padding:8px 12px;border:1px solid var(--line);border-radius:8px}
.options button[aria-pressed=true]{color:var(--primary);border-color:currentColor;background:#eef5ff}
</style>
