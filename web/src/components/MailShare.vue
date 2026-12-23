<script setup>
import { computed,ref } from 'vue'
import { CopyDocument, Download, Link, View } from '@element-plus/icons-vue'
import { api,report } from '../api/client.js'
import { shopQR } from '../shopQR.js'

const props=defineProps({batch:{type:Object,required:true}})
const emit=defineEmits(['changed'])
const show=ref(false),busy=ref(false),access=ref(null),field=ref()
const url=computed(()=>access.value?.token?new URL(import.meta.env.BASE_URL+'#/mail/'+access.value.token,location.origin).href:'')
const qr=computed(()=>url.value?shopQR(url.value):'')
async function open(){
  if(busy.value)return
  busy.value=true
  try{
    access.value=(await api.post('/inventory/mailing/share',{batchId:props.batch.id})).data
    show.value=true
  }catch(e){report(e);emit('changed')}
  finally{busy.value=false}
}
async function copy(){
  try{
    await navigator.clipboard.writeText(url.value)
    ElMessage.success('登记链接已复制')
  }catch{field.value?.select();ElMessage.info('请复制已选中的链接')}
}
async function rotate(){
  if(busy.value)return
  try{
    await ElMessageBox.confirm('本批旧链接和二维码将立即失效。已导入的名单、已登记的地址都会保留。','重置登记链接？',{
      confirmButtonText:'确认重置',cancelButtonText:'取消',type:'warning'
    })
    busy.value=true
    access.value=(await api.post('/inventory/mailing/reset',{batchId:props.batch.id,revision:access.value.revision})).data
    ElMessage.success('链接已更新，请重新分享')
    emit('changed')
  }catch(e){
    if(e!=='cancel'&&e!=='close'){show.value=false;emit('changed');report(e)}
  }finally{busy.value=false}
}
</script>

<template>
  <el-button type="primary" :icon="Link" :loading="busy" :disabled="!batch.active||!batch.total" @click="open">分享登记页</el-button>
  <el-dialog v-model="show" title="分享邮寄登记页" width="442px" align-center destroy-on-close
    :show-close="!busy" :close-on-click-modal="!busy" :close-on-press-escape="!busy" @closed="access=null">
    <div v-if="url" class="register-share">
      <h3>{{batch.name}}</h3>
      <img :src="qr" alt="邮寄登记二维码"/>
      <p>仅限本批名单内的员工，核对姓名和工号后填写。</p>
      <input ref="field" readonly :value="url" aria-label="邮寄登记链接" @click="$event.target.select()"/>
      <div>
        <el-button type="primary" :icon="CopyDocument" :disabled="busy" @click="copy">复制链接</el-button>
        <a :href="qr" :download="batch.name+'-邮寄登记二维码.png'"><Download/>下载二维码</a>
        <a :href="url" target="_blank" rel="noopener noreferrer"><View/>打开</a>
      </div>
      <button :disabled="busy" @click="rotate">重置登记链接</button>
    </div>
  </el-dialog>
</template>
<style scoped>
.register-share {text-align:center;overflow-wrap:anywhere}
.register-share img {display:block;width:min(240px,88%);margin:8px auto}
.register-share p {color:var(--muted);font-size:13px}
.register-share input {border:1px solid var(--line);padding:10px;width:100%;margin:12px 0 16px;background:#f5f9ff;color:#344766;border-radius:8px}
.register-share div,.register-share a {display:flex;align-items:center;gap:5px;color:var(--primary);justify-content:center}
.register-share div {gap:15px;flex-wrap:wrap}
.register-share a svg {width:17px}
.register-share>button {margin-top:20px;color:var(--error);font-size:13px}
</style>
