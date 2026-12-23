<script setup>
import { onBeforeUnmount, onMounted, ref } from 'vue'
import { useRouter } from 'vue-router'
import { api, errorMessage, user as readUser, logout } from '../api/client.js'
import { resolveScan } from '../domain.js'
import { Back, Camera, FullScreen, Picture, SwitchButton } from '@element-plus/icons-vue'

const router=useRouter(), user=readUser()
const cameraError=ref(''), cameraStarted=ref(false), startingCamera=ref(false)
const video=ref(), upload=ref(), manual=ref(''), reading=ref(false)
const navigating=ref(false)
let sequence=0, stream=null, timer, destroyed=false, resume=false

function stopCamera(){
  sequence++
  clearTimeout(timer)
  if(stream) stream.getTracks().forEach(track=>track.stop())
  stream=null
  if(video.value) video.value.srcObject=null
  cameraStarted.value=false
  startingCamera.value=false
}
async function go(value){
  if(navigating.value || destroyed) return
  navigating.value=true
  cameraError.value=''
  try{
    const path=await resolveScan(value,async code=>(await api.get('/claim-codes/'+code)).data)
    if(destroyed) return
    if(!path){cameraError.value='请使用员工的领取二维码、完整链接或 48 位凭证码';return}
    stopCamera()
    await router.push(path)
  }catch(error){
    // Avoid continuously retrying an unknown code visible in the camera.
    if(!destroyed){
      stopCamera()
      cameraError.value=errorMessage(error)
    }
  }finally{navigating.value=false}
}
function decoder(read){
  const canvas=document.createElement('canvas')
  const ctx=canvas.getContext('2d',{willReadFrequently:true})
  return (frame,w,h,photo=false)=>{
    const side=Math.min(w,h)
    const scale=Math.min(1,(photo?1500:680)/(photo?Math.max(w,h):side))
    const fromW=photo?w:side,fromH=photo?h:side
    const width=Math.round(fromW*scale),height=Math.round(fromH*scale)
    if(!width || !height) return ''
    if(canvas.width!==width || canvas.height!==height){canvas.width=width;canvas.height=height}
    ctx.drawImage(frame,(w-fromW)/2,(h-fromH)/2,fromW,fromH,0,0,width,height)
    return read(ctx.getImageData(0,0,width,height).data,width,height,{inversionAttempts:photo?'attemptBoth':'dontInvert'})?.data
  }
}
async function startCamera(){
  if(startingCamera.value || cameraStarted.value || destroyed || navigating.value || document.hidden) return
  cameraError.value=''
  if(!window.isSecureContext || !navigator.mediaDevices?.getUserMedia){
    cameraError.value='当前环境无法使用摄像头。请使用 HTTPS 浏览器，或选择二维码图片。'
    return
  }
  const request=++sequence
  startingCamera.value=true
  try{
    const device=await navigator.mediaDevices.getUserMedia({
      video:{facingMode:{ideal:'environment'},width:{ideal:1280},height:{ideal:960}},audio:false
    })
    if(request!==sequence){device.getTracks().forEach(track=>track.stop());return}
    stream=device
    const target=video.value
    target.srcObject=device
    await target.play()
    if(request!==sequence) return
    const {default:read}=await import('jsqr')
    if(request!==sequence) return
    const scan=decoder(read)
    cameraStarted.value=true
    device.getVideoTracks()[0]?.addEventListener('ended',()=>{
      if(request!==sequence) return
      stopCamera()
      cameraError.value='相机连接已中断，请重新开启。'
    },{once:true})
    function next(){
      if(request!==sequence) return
      if(!reading.value && !navigating.value && target.readyState>=2) {
        try{
          const value=scan(target,target.videoWidth,target.videoHeight)
          if(value) go(value)
        } catch{
          stopCamera()
          cameraError.value='暂时无法读取摄像头画面，请重新开启或选择二维码图片。'
          return
        }
      }
      if(request===sequence) timer=setTimeout(next,155)
    }
    next()
  }catch(error){
    if(request!==sequence) return
    stopCamera()
    cameraError.value=error.name==='NotAllowedError'
      ?'摄像头权限未授权。请在浏览器的网站设置中允许摄像头，然后点击“开启摄像头扫码”重试。'
      :'无法启动摄像头。请检查设备，或选择二维码图片。'
  }finally{
    if(request===sequence) startingCamera.value=false
  }
}
async function readPhoto(event){
  const file=event.target.files?.[0]
  event.target.value=''
  if(!file || reading.value || navigating.value) return
  if(file.size>12*1024*1024){cameraError.value='请选择不超过 12 MB 的图片';return}
  reading.value=true
  const src=URL.createObjectURL(file)
  try{
    const img=new Image()
    img.src=src
    const [{default:read}]=await Promise.all([import('jsqr'),img.decode()])
    const value=decoder(read)(img,img.naturalWidth,img.naturalHeight,true)
    if(!value) throw new Error()
    await go(value)
  }catch{cameraError.value='未识别到二维码，请使用清晰的领取码图片。'}
  finally{reading.value=false;URL.revokeObjectURL(src)}
}
function hide(){
  if(cameraStarted.value || startingCamera.value) {resume=true;stopCamera()}
}
function show(){
  if(!document.hidden && resume){resume=false;startCamera()}
}
function visibility(){document.hidden?hide():show()}
onMounted(()=>{
  document.addEventListener('visibilitychange',visibility)
  window.addEventListener('pagehide',hide)
  window.addEventListener('pageshow',show)
  if(document.hidden) resume=true
  else startCamera()
})
onBeforeUnmount(()=>{
  destroyed=true
  document.removeEventListener('visibilitychange',visibility)
  window.removeEventListener('pagehide',hide)
  window.removeEventListener('pageshow',show)
  stopCamera()
})
</script>

<template>
  <div class="staff-page">
    <header>
      <div class="public-brand"><FullScreen/> 现场核销</div>
      <div class="staff-header-actions">
        <el-button v-if="user.role !== 'STAFF'" text :icon="Back" @click="router.push('/admin/dashboard')">返回管理后台</el-button>
        <el-button text :icon="SwitchButton" @click="logout">退出</el-button>
      </div>
    </header>
    <main>
      <div class="scanner-copy">
        <h1>扫描员工领取二维码</h1>
        <p>将领取码放入取景框，识别后进入核销确认页</p>
      </div>
      <div class="scanner-shell" :class="{'is-idle':!cameraStarted}">
        <video ref="video" playsinline muted aria-label="扫码取景画面"></video>
        <div v-if="cameraStarted" class="sight" aria-hidden="true"><i/></div>
        <div v-else class="camera-consent">
          <Camera class="camera-consent-icon"/>
          <el-button type="primary" size="large" :loading="startingCamera" @click="startCamera">
            {{startingCamera?'正在开启摄像头':'开启摄像头扫码'}}
          </el-button>
          <p>请在浏览器提示时允许使用摄像头</p>
        </div>
      </div>
      <el-alert v-if="cameraError" :title="cameraError" type="warning" :closable="false"/>
      <el-button class="full-action" :icon="Picture" :loading="reading" :disabled="navigating" @click="upload.click()">从图片识别领取码</el-button>
      <input hidden ref="upload" type="file" accept="image/png,image/jpeg,image/webp" @change="readPhoto"/>
      <div class="manual-entry">
        <el-divider>或手动输入</el-divider>
        <el-input v-model="manual" :disabled="reading || navigating" @keyup.enter="go(manual)" size="large" placeholder="粘贴领取链接或凭证码">
          <template #append><el-button :loading="navigating" :disabled="reading" @click="go(manual)">查询</el-button></template>
        </el-input>
      </div>
    </main>
  </div>
</template>
<style scoped>
.staff-header-actions {display:flex;align-items:center}
.scanner-shell {position:relative;display:grid;place-items:center;width:min(100%,420px);aspect-ratio:1;margin-inline:auto;min-height:0;padding:0;border-radius:22px}
.scanner-shell video {display:block;position:absolute;inset:0;object-fit:cover;width:100%;height:100%}
.scanner-shell.is-idle video {opacity:0}
.sight {position:absolute;inset:10%;border-radius:18px;box-shadow:0 0 0 200px #02102c6b;background:
 linear-gradient(#f5ffff 0 0) left top,linear-gradient(#f5ffff 0 0) right top,
 linear-gradient(#f5ffff 0 0) left bottom,linear-gradient(#f5ffff 0 0) right bottom;
 background-size:38px 4px;background-repeat:no-repeat}
.sight:before {content:'';position:absolute;inset:0;transform:rotate(90deg);background:inherit;border-radius:inherit}
.sight i {position:absolute;top:46%;left:3%;right:3%;height:2px;background:#5cf2ff;box-shadow:0 0 14px #2bc6ff;animation:scan 2.7s ease-in-out infinite alternate}
@keyframes scan {from{top:9%}to{top:91%}}
.camera-consent {position:absolute;inset:0;display:flex;flex-direction:column;align-items:center;justify-content:center;gap:16px;color:#e0ecff}
.camera-consent-icon {width:46px;height:46px}
.camera-consent p {font-size:13px}
@media(max-height:735px){.scanner-shell{max-width:300px}}
</style>
