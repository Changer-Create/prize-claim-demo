<script setup>
import { computed, onBeforeUnmount, ref } from 'vue'
import { Download, Printer } from '@element-plus/icons-vue'
import ClaimPoster from './ClaimPoster.vue'
import { claimGuide, posterFileName } from '../claimGuide.js'
import { stateName } from '../domain.js'

const props=defineProps({qr:{type:Object,required:true},activity:Object})
const title=computed(()=>props.qr.activityName || props.activity?.name || props.qr.title || '跨活动统一领奖')
const poster=ref(null),busy=ref(false)
const instructions=computed(()=>claimGuide(props.activity))
let printFrame

async function copyLink(){
  try { await navigator.clipboard.writeText(props.qr.url);ElMessage.success('已复制领取链接') }
  catch { ElMessage.warning('请长按或选中链接手动复制') }
}

async function standalone(){
  const svg=poster.value.querySelector('svg').cloneNode(true)
  const mascot=svg.querySelector('[data-mascot]')
  const response=await fetch(mascot.getAttribute('href'),{cache:'force-cache'})
  if(!response.ok) throw Error('mascot')
  const file=await response.blob()
  const data=await new Promise((resolve,reject)=>{
    const reader=new FileReader()
    reader.onload=()=>resolve(reader.result)
    reader.onerror=reject
    reader.readAsDataURL(file)
  })
  mascot.setAttribute('href',data)
  return svg
}

function removePrintFrame(){
  printFrame?.remove()
  printFrame=undefined
}
onBeforeUnmount(removePrintFrame)

async function exportPoster(print){
  if(busy.value) return
  busy.value=true
  try {
    const svg=await standalone()
    if(!poster.value) return
    if(print){
      // Isolate the printable page from the admin shell and its responsive styles.
      removePrintFrame()
      const frame=document.createElement('iframe')
      printFrame=frame
      frame.title='A4 现场领奖海报'
      frame.style.cssText='position:fixed;border:0;width:1px;height:1px;left:-9999px;top:0'
      document.body.append(frame)
      const doc=frame.contentDocument
      doc.title=title.value+' · 扫码领奖'
      const style=doc.createElement('style')
      style.textContent='@page{size:A4 portrait;margin:0}html,body{padding:0;margin:0}svg{display:block;width:210mm;height:296.8mm;print-color-adjust:exact;-webkit-print-color-adjust:exact}'
      doc.head.append(style)
      const ready=Array.from(svg.querySelectorAll('image'),img=>new Promise((resolve,reject)=>{
        img.addEventListener('load',resolve,{once:true})
        img.addEventListener('error',reject,{once:true})
      }))
      doc.body.append(svg)
      await Promise.all([...ready,doc.fonts.ready])
      if(!frame.isConnected) return
      frame.contentWindow.addEventListener('afterprint',()=>frame.remove(),{once:true})
      frame.contentWindow.print()
    } else {
      const image=new Image()
      svg.setAttribute('width','2520')
      svg.setAttribute('height','3564')
      // A self-contained SVG keeps the original code and does not send a URL to a QR service.
      image.src='data:image/svg+xml;charset=utf-8,'+encodeURIComponent(new XMLSerializer().serializeToString(svg))
      await image.decode()
      const canvas=document.createElement('canvas')
      canvas.width=2520
      canvas.height=3564
      canvas.getContext('2d').drawImage(image,0,0,canvas.width,canvas.height)
      const png=await new Promise(resolve=>canvas.toBlob(resolve,'image/png'))
      if(!png) throw Error('png')
      if(!poster.value) return
      const link=document.createElement('a')
      link.href=URL.createObjectURL(png)
      link.download=posterFileName(title.value)
      link.click()
      setTimeout(()=>URL.revokeObjectURL(link.href),30000)
    }
  }catch{
    removePrintFrame()
    ElMessage.error('海报生成失败，请重试或下载原始二维码。')
  }finally {busy.value=false}
}
</script>

<template>
  <div class="poster-layout">
    <div ref="poster" class="poster-preview">
      <ClaimPoster :title="title" :code="qr.qrDataUrl" :activity="activity"/>
    </div>
    <div class="poster-actions">
      <div>
        <h3>{{title}}</h3>
        <p v-if="activity && activity.status!=='ACTIVE'" class="availability">活动{{stateName[activity.status]}}，{{activity.status==='ENDED'?'请确认活动状态后再分享。':'开始后才能领取。'}}</p>
        <p v-else>员工扫码查询奖品，按图中步骤领取。</p>
      </div>
      <div class="poster-buttons">
        <el-button type="primary" :disabled="busy" :icon="Printer" @click="exportPoster(true)">打印 A4 海报</el-button>
        <el-button :disabled="busy" :icon="Download" @click="exportPoster(false)">保存海报图片</el-button>
      </div>
      <p class="print-hint">请选择 A4 纵向、缩放 100%，关闭页眉和页脚。保存的图片可直接发到群里。</p>
      <div class="poster-link">
        <label for="claim-poster-url">领取链接</label>
        <el-input id="claim-poster-url" readonly :model-value="qr.url"><template #append><el-button @click="copyLink">复制链接</el-button></template></el-input>
        <a :href="qr.qrDataUrl" download="领取二维码.png">下载原始二维码</a>
      </div>
      <details>
        <summary>查看文字指引</summary>
        <ol><li v-for="step in instructions.steps" :key="step[0]">{{step[1]}}</li></ol>
        <p>{{instructions.note.join(' ')}}</p>
      </details>
    </div>
  </div>
</template>

<style scoped>
.poster-layout {display:grid;grid-template-columns:minmax(0,1.15fr) minmax(290px,1fr);gap:25px;align-items:center}
.poster-preview {padding:12px;background:#edf5ff;border-radius:13px;display:flex;justify-content:center}
.poster-preview svg {width:100%;height:auto;max-height:66vh;display:block;max-width:46.7vh;box-shadow:0 3px 14px #153a7414}
.poster-actions {display:grid;gap:16px;min-width:0;grid-template-columns:100%;color:var(--navy)}
.poster-actions h3 {font-size:21px;overflow-wrap:anywhere;line-height:1.45;max-height:5.8em;overflow-y:auto;margin-bottom:6px}
.poster-actions p,.poster-actions ol {color:#4a617f;line-height:1.65;font-size:14px}
.poster-actions p.availability {color:#96501a}
.poster-buttons {display:grid;gap:10px}
.poster-buttons .el-button {width:100%;min-height:42px}
.poster-actions p.print-hint {font-size:13px;margin-top:-7px}
.poster-link {border-top:1px solid var(--line);padding-top:16px;display:grid;grid-template-columns:100%;gap:10px}
.poster-link label {font-weight:600}
.poster-link a {font-size:14px;color:#175ad1;width:fit-content}
.poster-link a:hover {text-decoration:underline}
.poster-actions summary {cursor:pointer;font-weight:600;font-size:14px}
.poster-actions ol {padding-left:22px;margin:9px 0}
@media(max-width:720px) {
  .poster-layout {grid-template-columns:100%;gap:13px}
  .poster-preview {padding:6px}
  .poster-preview svg {max-height:58vh;max-width:41vh}
  .poster-actions {gap:12px}
  .poster-buttons {grid-template-columns:repeat(auto-fit,minmax(140px,1fr));gap:7px}
  .poster-actions h3 {font-size:17px;margin-bottom:2px}
  .poster-actions p {font-size:13px}
}
</style>
