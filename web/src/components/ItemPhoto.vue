<script setup>
import { computed, ref } from 'vue'
import { Upload } from '@element-plus/icons-vue'
import { compressPicture } from '../api/shopImages.js'
import { asList } from '../gallery.js'
import { report } from '../api/client.js'

const props=defineProps({
  modelValue:[String,Array], current:Array, disabled:Boolean, compact:Boolean,
  label:{type:String,default:'物品'}, failed:Boolean
})
const emit=defineEmits(['update:modelValue','processing'])
const picker=ref(),processing=ref(false)
const photos=computed(()=>props.modelValue===undefined?props.current||[]:asList(props.modelValue))
const waiting=computed(()=>photos.value.some(v=>!v))
const locked=computed(()=>props.disabled||processing.value||waiting.value)
function change(list){
  emit('update:modelValue',list.length?list:null)
}
function move(index,offset){
  const list=photos.value.slice()
  list.splice(index+offset,0,...list.splice(index,1))
  change(list)
}
async function pick(event){
  const files=Array.from(event.target.files)
  event.target.value=''
  if(!files.length||locked.value)return
  processing.value=true
  emit('processing',true)
  try {
    if(files.length+photos.value.length>9)throw Error('每件商品最多 9 张图片，请减少选择或先移除原图')
    const list=photos.value.slice()
    for(const file of files){
      const picture=await compressPicture(file)
      if(!list.includes(picture))list.push(picture)
    }
    if(list.length!==photos.value.length)change(list)
    else ElMessage.info('这些图片已在相册中')
  }catch(e){report(e)}
  finally {processing.value=false;emit('processing',false)}
}
</script>
<template>
  <div class="item-photo" :class="{compact}" :aria-busy="processing">
    <input ref="picker" type="file" multiple hidden accept="image/jpeg,image/png,image/webp"
      :aria-label="label+'图片文件'" :disabled="locked" @change="pick"/>
    <div v-if="photos.length&&!waiting" class="gallery">
      <div v-for="(photo,index) in photos" :key="index" class="tile">
        <el-image :src="photo" fit="contain" :alt="label+'图片 '+(index+1)" :preview-src-list="photos"
          :initial-index="index" preview-teleported hide-on-click-modal :z-index="4000"/>
        <span>{{index===0?'封面':index+1}}</span>
        <div class="controls">
          <button type="button" aria-label="前移" :disabled="locked||!index" @click="move(index,-1)">←</button>
          <button type="button" aria-label="后移" :disabled="locked||index===photos.length-1" @click="move(index,1)">→</button>
          <button type="button" aria-label="移除图片" :disabled="locked" @click="change(photos.filter((_,i)=>i!==index))">×</button>
        </div>
      </div>
    </div>
    <p v-if="waiting">{{failed?'原图加载失败，请刷新或清空后重新上传':'正在加载原图…'}}</p>
    <div class="tools">
      <el-button v-if="photos.length<9" :icon="Upload" :loading="processing" plain type="primary" :disabled="locked" @click="picker.click()">
        {{photos.length?'添加图片':'上传图片'}}
      </el-button>
      <span v-if="photos.length">{{photos.length}}/9</span>
      <el-button v-if="photos.length" link type="danger" :disabled="disabled||processing" @click="change([])">清空</el-button>
      <el-button v-if="modelValue!==undefined&&!compact" link type="primary" :disabled="locked" @click="emit('update:modelValue',undefined)">撤销修改</el-button>
    </div>
    <p v-if="!compact">可多选 9 张，每张不超过 16 MB。用箭头排序，第一张为封面。</p>
  </div>
</template>
<style scoped>
.item-photo{min-width:0;display:grid;gap:9px}
.gallery,.tools,.controls{display:flex;align-items:center;gap:8px;flex-wrap:wrap}
.tools .el-button{margin:0}
.tile{position:relative;background:#f2f6fc;border:1px solid var(--line);border-radius:10px;overflow:hidden;width:100px}
.tile .el-image{width:100%;height:78px;display:block}
.tile span{position:absolute;top:2px;left:2px;color:white;font-size:11px;background:#174888cc;padding:2px 5px;border-radius:5px;pointer-events:none}
.controls{gap:0;background:white}
.controls button{flex:1;min-height:32px;color:#155af4;font-size:17px}
.controls button:disabled{opacity:.3}
.controls button:last-child{color:#c33235}
.item-photo p,.tools span{font-size:13px;color:var(--muted);line-height:1.5}
.compact .gallery{flex-wrap:nowrap;overflow-x:auto}
.compact .tile{flex:none;width:94px}
.compact .el-image{height:55px}
</style>
