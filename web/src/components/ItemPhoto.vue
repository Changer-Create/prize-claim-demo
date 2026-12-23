<script setup>
import { computed, ref } from 'vue'
import { Picture, Upload } from '@element-plus/icons-vue'
import { compressPicture } from '../api/shopImages.js'
import { report } from '../api/client.js'

const props=defineProps({
  modelValue:String, current:String, hasImage:Boolean, disabled:Boolean, compact:Boolean,
  label:{type:String,default:'物品'}, failed:Boolean
})
const emit=defineEmits(['update:modelValue','processing'])
const picker=ref(),processing=ref(false)
const photo=computed(()=>props.modelValue===undefined?props.current:props.modelValue)
const exists=computed(()=>!!photo.value||(props.hasImage&&props.modelValue===undefined))
const action=computed(()=>exists.value?'更换图片':'上传图片')
async function pick(event){
  const file=event.target.files?.[0]
  event.target.value=''
  if(!file||processing.value||props.disabled)return
  processing.value=true
  emit('processing',true)
  try {emit('update:modelValue',await compressPicture(file))}
  catch(e){report(e)}
  finally {processing.value=false;emit('processing',false)}
}
</script>

<template>
  <div class="item-photo" :class="{compact}" :aria-busy="processing">
    <input ref="picker" type="file" hidden accept="image/jpeg,image/png,image/webp"
      :aria-label="label+'图片文件'" :disabled="disabled||processing" @change="pick"/>
    <el-image v-if="photo" class="photo-preview" :src="photo" fit="contain" :alt="label+'图片预览'"
      :preview-src-list="[photo]" preview-teleported hide-on-click-modal :z-index="4000"/>
    <div v-else-if="!compact" class="photo-placeholder" aria-hidden="true">
      <Picture/><span>{{exists?(failed?'加载失败':'加载中'):'暂无图片'}}</span>
    </div>
    <div class="photo-tools">
      <div class="photo-actions">
        <el-button :icon="compact&&exists?undefined:Upload" :loading="processing" :link="compact&&exists" :plain="!compact||!exists"
          type="primary" :disabled="disabled" :aria-label="label+action" @click="picker.click()">
          {{processing?'处理中':compact&&exists?'更换':action}}
        </el-button>
        <el-button v-if="exists" link type="danger" :aria-label="label+'移除图片'" :disabled="disabled||processing"
          @click="emit('update:modelValue',null)">移除</el-button>
        <el-button v-else-if="hasImage&&!compact" link type="primary" :disabled="disabled||processing"
          @click="emit('update:modelValue',undefined)">恢复原图</el-button>
      </div>
      <p v-if="!compact">支持 JPG、PNG、WebP，单张不超过 16 MB。上传时自动压缩。</p>
    </div>
  </div>
</template>

<style scoped>
.item-photo,.photo-actions,.photo-placeholder {display:flex;align-items:center;gap:10px}
.item-photo {gap:16px;min-width:0}
.photo-actions {flex-wrap:wrap;gap:4px 12px}
.photo-actions .el-button {margin:0}
.photo-actions .el-button.is-link {min-height:32px;padding-inline:0}
.photo-tools p,.photo-placeholder {color:var(--muted);font-size:13px;line-height:1.55}
.photo-tools p {margin:6px 0 0}
.photo-preview,.photo-placeholder {flex:none;width:94px;height:94px;border-radius:10px;background:#f1f6ff;border:1px solid #dbe7fa}
.photo-placeholder {flex-direction:column;justify-content:center;gap:4px;border-style:dashed}
.photo-placeholder svg {width:24px;height:24px;color:#7798c4}
.compact {gap:7px}
.compact .photo-preview {width:38px;height:38px;border-radius:6px}
.compact .photo-actions {gap:0 8px}
.compact .el-button {font-size:13px;padding-inline:9px}
.compact .el-button.is-link {padding-inline:0}
@media(max-width:620px){
  .item-photo:not(.compact) {gap:11px}
  .photo-preview,.photo-placeholder {width:78px;height:78px}
  .photo-tools p {font-size:12px}
  .photo-actions {gap:2px 8px}
  .photo-actions .el-button:not(.is-link) {padding-inline:9px}
}
</style>
