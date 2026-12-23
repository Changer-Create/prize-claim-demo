<script setup>
import { computed, ref } from 'vue'
import { CopyDocument, Download, Link, View } from '@element-plus/icons-vue'
import { api, report } from '../api/client.js'
import { shopQR } from '../shopQR.js'

const emit=defineEmits(['preview'])
const open=ref(false), token=ref(''), busy=ref(false), field=ref()
const url=computed(()=>token.value?new URL(import.meta.env.BASE_URL+'#/shop/'+token.value,location.origin).href:'')
const qr=computed(()=>url.value?shopQR(url.value):'')
async function show(){
  if(busy.value)return
  busy.value=true
  try {
    token.value=(await api.get('/inventory/shop/link')).data.token
    open.value=true
  } catch(e){report(e)}
  finally {busy.value=false}
}
async function copy(){
  try {
    await navigator.clipboard.writeText(url.value)
    ElMessage.success('内部链接已复制')
  } catch {
    field.value?.select()
    ElMessage.info('请复制已选中的链接')
  }
}
async function reset(){
  if(busy.value)return
  try{
    await ElMessageBox.confirm('旧链接和已发出的二维码将立即失效。已有申领单及预留库存会保留，请重新分享新链接。','重置橱窗链接？',{
      confirmButtonText:'重置链接',cancelButtonText:'取消',type:'warning'
    })
    busy.value=true
    token.value=(await api.post('/inventory/shop/reset',{token:token.value})).data.token
    ElMessage.success('已生成新的内部链接和二维码')
  } catch(e){if(e.response)open.value=false;report(e)}
  finally{busy.value=false}
}
</script>
<template>
  <el-button type="primary" :icon="Link" :loading="busy" @click="show">分享橱窗</el-button>
  <el-dialog v-model="open" title="分享文创橱窗" width="450px" align-center :show-close="!busy" destroy-on-close @closed="token=''">
    <div v-if="url" class="shop-share">
      <img :src="qr" alt="文创橱窗内部申领二维码"/>
      <p>持链接或二维码者可查看上架库存并申请，请仅在内部分享。</p>
      <input ref="field" readonly aria-label="橱窗内部链接" :value="url" @click="$event.target.select()"/>
      <div class="share-actions">
        <el-button type="primary" :icon="CopyDocument" :disabled="busy" @click="copy">复制链接</el-button>
        <a :href="qr" download="文创橱窗-内部申领二维码.png"><Download/>下载二维码</a>
        <button class="open-preview" :disabled="busy" @click="open=false;emit('preview')"><View/>橱窗预览</button>
      </div>
      <button :disabled="busy" class="reset" @click="reset">重置分享链接</button>
    </div>
  </el-dialog>
</template>
<style scoped>
.shop-share {text-align:center}
.shop-share img {display:block;width:min(248px,88%);margin:0 auto 12px}
.shop-share p {font-size:13px;color:var(--muted)}
.shop-share input {border:1px solid var(--line);background:#f6f9ff;border-radius:9px;width:100%;padding:10px;margin:14px 0;color:#314664}
.share-actions,.share-actions a,.open-preview {display:flex;align-items:center;justify-content:center;gap:6px;color:var(--primary)}
.share-actions {gap:16px;flex-wrap:wrap}
.share-actions a svg,.open-preview svg {width:17px}
.reset {margin-top:22px;font-size:13px;color:var(--error)}
</style>
