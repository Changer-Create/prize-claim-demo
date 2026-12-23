<script setup>
import { computed, onMounted, onBeforeUnmount, reactive, ref } from 'vue'
import { useRoute } from 'vue-router'
import { ArrowRight, Box, Check, Lock, Location, User, Postcard, Phone, Van, EditPen } from '@element-plus/icons-vue'
import { api, errorMessage } from '../api/client.js'
import { mailingAddress, shippingAddress } from '../mailing.js'
import { newReceipt } from '../shop.js'

const token=String(useRoute().params.token||'')
const batch=ref(''), stage=ref('loading'), error=ref(''), busy=ref(false)
const employee=reactive({employeeName:'',employeeNo:''})
const draft=reactive({recipient:'',phone:'',region:'',address:''})
const review=ref(null), previous=ref(false)
const steps=['核验身份','填写地址','确认提交']
const step=computed(()=>({identity:0,details:1,review:2,done:3}[stage.value]??-1))
let permit='', requestId='', epoch=0
function post(path,fields={}){
  return api.post('/public/mailing/'+path,{...fields,token}).then(r=>r.data)
}
function wipe(){
  permit='';requestId=''
  Object.assign(employee,{employeeName:'',employeeNo:''})
  Object.assign(draft,{recipient:'',phone:'',region:'',address:''})
  review.value=null
}
function setStage(next){
  error.value=''
  stage.value=next
  window.scrollTo(0,0)
}
function reject(message){
  wipe()
  setStage('unavailable')
  error.value=message
}
async function load(){
  const serial=++epoch
  busy.value=false
  batch.value=''
  wipe()
  setStage('loading')
  if(!/^[a-f0-9]{48}$/.test(token)){reject('请使用管理员分享的完整链接或二维码。');return}
  try{
    const info=await post('info')
    if(epoch!==serial)return
    batch.value=info.name
    setStage('identity')
  }catch(e){if(epoch===serial)reject(errorMessage(e))}
}
async function verify(){
  if(busy.value)return
  employee.employeeName=employee.employeeName.trim()
  employee.employeeNo=employee.employeeNo.trim()
  if(!employee.employeeName||!employee.employeeNo){error.value='请填写姓名和工号';return}
  busy.value=true
  error.value=''
  const serial=epoch
  try{
    const data=await post('verify',employee)
    if(epoch!==serial)return
    if(data.registered){complete(true);return}
    if(!data.permit)throw new Error('未能完成核验，请重试')
    permit=data.permit
    draft.recipient=employee.employeeName
    setStage('details')
  }catch(e){if(serial===epoch)error.value=errorMessage(e)}
  finally{if(serial===epoch)busy.value=false}
}
function confirm(){
  try{
    const fresh=mailingAddress(draft)
    if(!requestId||JSON.stringify(fresh)!==JSON.stringify(review.value))requestId=newReceipt()
    review.value=fresh
    Object.assign(draft,fresh)
    setStage('review')
  }catch(e){error.value=errorMessage(e)}
}
function complete(already){
  wipe()
  previous.value=already
  setStage('done')
}
async function submit(){
  if(busy.value||!permit||!review.value)return
  busy.value=true
  error.value=''
  const serial=epoch
  try{
    const data=await post('submit',{...employee,...review.value,requestId,permit})
    if(epoch!==serial)return
    if(!data.registered)throw new Error('未收到确认')
    complete(false)
  }catch(e){
    if(epoch!==serial)return
    if(e.response?.status===403)reject(errorMessage(e))
    else if(!e.response)error.value='网络中断，暂未确认登记结果。请保持内容不变重试，或重新核验查看状态。'
    else error.value=errorMessage(e)
  }finally{if(epoch===serial)busy.value=false}
}
function leave(){
  epoch++
  wipe()
  stage.value='loading'
}
function restore(event){if(event.persisted)load()}
onMounted(()=>{
  window.addEventListener('pagehide',leave)
  window.addEventListener('pageshow',restore)
  load()
})
onBeforeUnmount(()=>{
  window.removeEventListener('pagehide',leave)
  window.removeEventListener('pageshow',restore)
  leave()
})
</script>
<template>
  <main class="mail-page">
    <section class="mail-wrap">
      <header class="mail-brand"><img src="/box.svg" alt=""/>文创库存<span></span><Van/>邮寄服务</header>
      <section class="mail-sheet">
        <div class="mail-banner">
          <div><div class="batch" v-if="batch">{{batch}}</div><h1>邮寄地址登记</h1></div>
          <img v-if="stage==='done'" src="/stickers/done.webp" alt="立小麒"/>
          <img v-else src="/stickers/stock.webp" alt="立小麒"/>
        </div>
        <div v-if="stage==='loading'" class="mail-state" role="status">正在打开登记页…</div>
        <div v-else-if="stage==='unavailable'" class="mail-state">
          <h2>暂时无法登记</h2><p role="alert">{{error}}</p>
          <button class="primary" @click="load">重新打开</button>
        </div>
        <div v-else-if="stage==='done'" class="mail-state done">
          <Check/><h2>{{previous?'本批次已登记':'邮寄地址已提交'}}</h2>
          <p>无需重复提交。如需修改，请联系管理员退回重填。</p>
          <button class="quiet" @click="load">返回登记首页</button>
        </div>
        <div v-else class="mail-body">
          <ol aria-label="登记进度">
            <li v-for="(label,n) in steps" :key="label" :class="{active:step===n,passed:step>n}" :aria-current="step===n?'step':undefined">
              <span><Check v-if="step>n"/><template v-else>{{n+1}}</template></span>{{label}}
            </li>
          </ol>
          <form @input="error=''" v-if="stage==='identity'" @submit.prevent="verify" autocomplete="off">
            <p class="intro">请填写登记名单中的姓名和工号。</p>
            <label>员工姓名<div class="control"><User/><input v-model="employee.employeeName" aria-label="员工姓名" :disabled="busy" maxlength="60" placeholder="请输入姓名" autocomplete="off" enterkeyhint="next"/></div></label>
            <label>员工工号<div class="control"><Postcard/><input v-model="employee.employeeNo" aria-label="员工工号" :disabled="busy" maxlength="48" placeholder="请输入完整工号，保留开头的 0" autocomplete="off" autocapitalize="off" enterkeyhint="go"/></div></label>
            <p v-if="error" role="alert">{{error}}</p>
            <button class="primary" type="submit" :disabled="busy">{{busy?'正在核验…':'核验并填写地址'}}<ArrowRight/></button>
          </form>
          <form @input="error=''" v-else-if="stage==='details'" autocomplete="off" @submit.prevent="confirm">
            <div class="mail-verified"><Check/>身份已核验<button type="button" @click="load">重新核验</button></div>
            <label>收件人<div class="control"><User/><input v-model="draft.recipient" aria-label="收件人" maxlength="60" placeholder="请输入收件人姓名" enterkeyhint="next"/></div></label>
            <label>手机号码<div class="control"><Phone/><input v-model="draft.phone" aria-label="手机号码" type="tel" maxlength="22" inputmode="tel" placeholder="请输入 11 位手机号码" enterkeyhint="next"/></div></label>
            <label>省市区<div class="control"><Location/><input v-model="draft.region" aria-label="省市区" maxlength="100" placeholder="省 / 市 / 区（县）" enterkeyhint="next"/></div></label>
            <label>详细地址<textarea v-model="draft.address" aria-label="详细地址" rows="2" maxlength="200" placeholder="街道、楼栋、单元及门牌号"></textarea></label>
            <p v-if="error" role="alert">{{error}}</p>
            <button class="primary" type="submit">核对收件信息<ArrowRight/></button>
          </form>
          <form v-else-if="stage==='review'" @submit.prevent="submit">
            <p class="intro">请核对电话和门牌号，提交后需联系管理员修改。</p>
            <div class="review">
              <h2><Box/>收件信息</h2>
              <dl>
                <dt>收件人</dt><dd>{{review.recipient}}</dd>
                <dt>手机号码</dt><dd>{{review.phone}}</dd>
                <dt>收件地址</dt><dd>{{shippingAddress(review)}}</dd>
              </dl>
            </div>
            <p v-if="error" role="alert">{{error}}</p>
            <div class="confirm-actions">
              <button type="button" class="edit" :disabled="busy" @click="setStage('details')"><EditPen/>修改</button>
              <button class="primary" type="submit" :disabled="busy">{{busy?'正在提交…':'确认提交'}}</button>
            </div>
          </form>
        </div>
      </section>
      <footer><Lock/>收件信息仅供管理员办理本次邮寄。</footer>
    </section>
  </main>
</template>
<style scoped src="../styles/mailing.css"></style>
