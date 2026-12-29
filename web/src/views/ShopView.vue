<script setup>
import { computed, onBeforeUnmount, onMounted, reactive, ref, watch } from 'vue'
import { useRoute } from 'vue-router'
import { Check, Close, Document, Picture, Refresh, Search } from '@element-plus/icons-vue'
import { api, errorMessage } from '../api/client.js'
import { useShopImages } from '../api/shopImages.js'
import { fmt, when } from '../domain.js'
import { buttonLabel, newReceipt, cardsFor, categoriesFor, previewCatalog, mayApply, receiptKey, receipts, shopStates } from '../shop.js'

import { matching, pickOptions, labelOf } from '../products.js'
import VariantPicker from '../components/VariantPicker.vue'

// Only the authenticated management page mounts this component with adminPreview.
const props=defineProps({adminPreview:Boolean,phonePreview:Boolean})
const route=useRoute()
const token=props.adminPreview?null:String(route.params.token||'')
const shopRoot=ref()
const items=ref([]), keyword=ref(''), category=ref(''), onlyAvailable=ref(false)
const categories=computed(()=>categoriesFor(items.value))
const cards=computed(()=>cardsFor(items.value,{category:category.value,keyword:keyword.value,onlyAvailable:onlyAvailable.value}))
const denied=ref(false), loading=ref(false), problem=ref(''), ready=ref(false)
const preview=ref(null), selecting=ref(false), applied=ref(null), picks=ref({})
const form=reactive({applicant:'',department:'',reason:''})
const submitting=ref(false), formError=ref(''), recordOpen=ref(false), recordBusy=ref(false)
const records=ref([]), recordError=ref(''), savedLocally=ref(true)
const {images,failed:photoError,fetchImages,clear}=useShopImages(token,deny)
let lastLoad=0, receipt='', previousPayload='', sessionReceipts=[], disposed=false
function deny(){
  clear()
  resetOrder()
  denied.value=true
  items.value=[]
  records.value=[]
  preview.value=null
  selecting.value=false
  applied.value=null
  recordOpen.value=false
  problem.value=props.adminPreview?'请重新登录管理后台。':'请向管理员索取最新的分享链接或二维码。'
}
function shop(path,body={}){
  if(props.adminPreview)throw new Error('预览模式下无法操作申领')
  return api.post('/public/shop/'+path,{...body,token}).then(r=>r.data)
}
async function load(){
  if(loading.value || disposed || denied.value)return
  if(!props.adminPreview&&!/^[a-f0-9]{48}$/.test(token)){deny();return}
  loading.value=true
  problem.value=''
  try{
    const data=props.adminPreview
      ? previewCatalog((await api.get('/inventory/overview')).data.items)
      : await shop('catalog')
    if(disposed || denied.value)return
    items.value=data
    ready.value=true
    lastLoad=Date.now()
    if(!categories.value.includes(category.value))category.value=''
    for(const target of [preview]){
      if(!target.value)continue
      const previous=variant.value
      target.value=cards.value.find(c=>c.key===target.value.key)||null
      if(!target.value)continue
      if(!pool.value.length)picks.value=pickOptions(target.value)
      if(previous&&!target.value.variants.some(v=>v.id===previous.id&&v.name===previous.name)){
        target.value=null
        problem.value='所选规格已更新，请重新选择。'
      }
    }
    fetchImages(data)
  } catch(e){
    if(e.response?.status===403&&!props.adminPreview)deny()
    else problem.value=ready.value?'库存暂未刷新，请检查网络后重试。':errorMessage(e)
  } finally {loading.value=false}
}
function restore(event){
  if(event.persisted && !submitting.value)load()
}
function refreshOnReturn(){
  if(document.visibilityState==='visible' && Date.now()-lastLoad>45000 && !submitting.value)load()
}
onMounted(()=>{ load();window.addEventListener('pageshow',restore);document.addEventListener('visibilitychange',refreshOnReturn) })
onBeforeUnmount(()=>{disposed=true;window.removeEventListener('pageshow',restore);document.removeEventListener('visibilitychange',refreshOnReturn)})
function resetFilter(){
  keyword.value='';category.value='';onlyAvailable.value=false
}
watch([keyword,category,onlyAvailable],()=>{
  if(props.adminPreview)shopRoot.value?.scrollTo(0,0)
  else if(window.scrollY>10)window.scrollTo(0,0)
})
const active=computed(()=>preview.value)
const pool=computed(()=>active.value?matching(active.value.variants,picks.value):[])
const variant=computed(()=>pool.value.length===1?pool.value[0]:null)
const picture=computed(()=>pool.value.find(i=>i.image_key)?.image_key||
  active.value?.variants.find(i=>i.image_key&&i.color===picks.value.color)?.image_key||
  (picks.value.color==null?active.value?.image_key:null))
function pick(k,value){
  picks.value=pickOptions(active.value,picks.value,k,value)
  formError.value=''
}
function inspect(card){
  picks.value=pickOptions(card)
  preview.value=card
}
const multi=ref(false), draft=ref([])
let serial=0
const catalog=computed(()=>new Map(cardsFor(items.value).map(c=>[c.key,c])))
const checked=computed(()=>new Set(draft.value.map(l=>l.key)))
const lines=computed(()=>draft.value.map(line=>{
  const group=catalog.value.get(line.key)
  const options=group?matching(group.variants,line.picks):[]
  const item=options.length===1?options[0]:null
  const stale=!group||(line.id!=null&&(item?.id!==line.id||item.name!==line.name))
  const photo=options.find(v=>v.image_key)?.image_key
  return {line,group,item,stale,photo}
}))
const total=computed(()=>draft.value.reduce((a,l)=>a+(l.qty||0),0))
function setOptions(line,group,values){
  line.picks=values
  const matches=matching(group.variants,values)
  line.id=matches.length===1?matches[0].id:null
  line.name=matches.length===1?matches[0].name:null
  formError.value=''
}
function addLine(card,values=pickOptions(card),index=draft.value.length){
  const line={uid:++serial,key:card.key,title:card.title,qty:1}
  setOptions(line,card,values)
  draft.value.splice(index,0,line)
}
function toggle(card){
  if(checked.value.has(card.key))draft.value=draft.value.filter(l=>l.key!==card.key)
  else if(mayApply(card))addLine(card,pickOptions(card))
}
function resetOrder(){
  draft.value=[]
  multi.value=selecting.value=false
  formError.value=''
}
function start(card){
  if(!mayApply(card)||loading.value)return
  if(multi.value){toggle(card);preview.value=null;return}
  draft.value=[]
  addLine(card,preview.value?picks.value:pickOptions(card))
  preview.value=null
  selecting.value=true
}
function removeLine(index){
  draft.value.splice(index,1)
  formError.value=''
  if(!draft.value.length)selecting.value=false
}
function addMore(){
  multi.value=true
  selecting.value=false
}
function buildLines(){
  const merged=new Map()
  for(const {item,line,stale} of lines.value){
    if(stale||!mayApply(item))throw Error(line.title+' 请重新选择可申领的规格')
    const quantity=(merged.get(item.id)?.quantity||0)+line.qty
    if(!Number.isSafeInteger(line.qty)||line.qty<1||quantity>Math.min(item.available,100000000))
      throw Error(item.name+' 可申领 '+item.available+'，请核对合计数量')
    merged.set(item.id,{itemId:item.id,itemName:item.name,quantity})
  }
  if(!merged.size||merged.size>100)throw Error('每单可选 1 至 100 个不同规格')
  return [...merged.values()]
}
function savedReceipts(){
  try { return receipts(JSON.stringify([...sessionReceipts,...receipts(localStorage.getItem(receiptKey))])) }
  catch { return sessionReceipts }
}
function remember(key){
  sessionReceipts=[...new Set([key,...savedReceipts()])].slice(0,100)
  try {localStorage.setItem(receiptKey,JSON.stringify(sessionReceipts)); savedLocally.value=true}
  catch {savedLocally.value=false}
}
async function submit(){
  if(props.adminPreview||submitting.value)return
  formError.value=''
  const payload={applicant:form.applicant.trim(),department:form.department.trim(),reason:form.reason.trim()}
  try{payload.lines=buildLines()}catch(e){formError.value=e.message;return}
  if(!payload.applicant||!payload.department||!payload.reason){formError.value='请填写姓名、部门和申领原因';return}
  submitting.value=true
  try {
    const fingerprint=JSON.stringify(payload)
    if(!receipt||fingerprint!==previousPayload){
      receipt=newReceipt()
      previousPayload=fingerprint
    }
    const result=await shop('apply',{...payload,receipt})
    remember(receipt)
    resetOrder()
    applied.value=result
    Object.assign(form,{applicant:'',department:'',reason:''})
    previousPayload=''
    load()
  } catch(e) {
    if(e.response?.status===403)deny()
    else if(!e.response){
      if(receipt)remember(receipt)
      formError.value='未收到提交结果，可在「我的申领」核对。保持内容不变重试不会重复提交。'
    } else {formError.value=errorMessage(e);if(e.response.status===409)load()}
  } finally {submitting.value=false}
}
async function showRecords(){
  if(props.adminPreview||recordBusy.value)return
  applied.value=null
  recordOpen.value=true
  recordError.value=''
  recordBusy.value=true
  records.value=[]
  try{
    const data=await shop('requests',{receipts:savedReceipts()})
    if(!denied.value)records.value=data
  } catch(e){
    if(e.response?.status===403)deny()
    else recordError.value=errorMessage(e)
  } finally {recordBusy.value=false}
}
</script>
<template>
  <div ref="shopRoot" class="shop">
    <header class="shop-header">
      <div class="shop-width">
        <div class="signature">
          <div class="logo"><svg aria-hidden="true" viewBox="0 0 66 51" fill="currentColor"><path d="M14 4 29 1 18 36 41 31 37 44 0 51Z M48 17 61 14 52 46 39 48Z"/><ellipse cx="58" cy="6.8" rx="7.3" ry="6.6"/></svg><span class="sr">Li</span>物铺</div>
          <h1>文创橱窗</h1>
          <img src="/stickers/stock.webp" alt="立小麒"/>
        </div>
        <template v-if="!denied">
          <label class="shop-search">
            <Search/><input v-model="keyword" placeholder="搜索物品、颜色或尺码" aria-label="搜索物品、颜色或尺码" type="search" maxlength="80"/>
            <button v-if="keyword" aria-label="清空搜索" @click="keyword=''"><Close/></button>
          </label>
          <div class="shop-tools">
            <button class="mine" :disabled="adminPreview" :title="adminPreview?'预览不显示个人申领记录':undefined" @click="showRecords"><Document/><span>我的申领</span></button>
            <button :disabled="loading" aria-label="刷新库存" title="刷新库存" @click="load"><Refresh :class="{spin:loading}"/></button>
          </div>
        </template>
      </div>
    </header>
    <main class="shop-width">
      <nav v-if="!denied" aria-label="筛选货品" class="shop-filters">
        <div class="category-tabs">
          <button v-for="cat in ['',...categories]" :key="cat" :aria-pressed="category===cat" @click="category=cat">{{cat||'全部'}}</button>
        </div>
        <button class="batch-toggle" :aria-pressed="multi" @click="multi?resetOrder():multi=true">{{multi?'取消多选':'多件申领'}}</button>
        <button class="available-toggle" role="switch" :aria-checked="onlyAvailable" @click="onlyAvailable=!onlyAvailable">
          <span aria-hidden="true"></span>仅看可申领
        </button>
      </nav>
      <section v-if="denied" class="shop-empty">
        <img src="/stickers/hello.webp" alt=""/><h2>{{adminPreview?'预览权限已失效':'橱窗链接无效或已更新'}}</h2><p>{{problem}}</p>
      </section>
      <template v-else>
        <div v-if="problem || photoError" role="alert" class="shop-problem">{{problem||'部分图片未加载'}} <button @click="load">重新加载</button></div>
        <div v-if="!ready && loading" class="product-grid" aria-label="正在加载货品" aria-busy="true">
          <div v-for="n in 12" :key="n" class="product skeleton"><div class="product-photo"></div><span></span></div>
        </div>
        <div v-else-if="cards.length" class="product-grid">
          <article v-for="card in cards" :key="card.key" class="product" :class="{chosen:multi&&checked.has(card.key)}">
            <label class="pick-card" v-if="multi">
              <input type="checkbox" :aria-label="'勾选'+card.title" :checked="checked.has(card.key)"
                :disabled="loading||(!checked.has(card.key)&&!mayApply(card))" @change="toggle(card)"/>
            </label>
            <button type="button" class="product-photo" :aria-label="'查看'+card.title" @click="inspect(card)">
              <img v-if="images[card.image_key]" :src="images[card.image_key]" :alt="card.title" loading="lazy" decoding="async"/>
              <span v-else-if="!card.image_key||photoError" class="no-photo"><Picture/>{{card.image_key?'图片加载失败':'暂无图片'}}</span>
              <span v-else class="waiting"></span>
            </button>
            <h2 :title="card.title" @click="inspect(card)"><button @click.stop="inspect(card)">{{card.variants.length===1?card.variants[0].name:card.title}}</button></h2>
            <p class="variation-summary" v-if="card.variants.length>1">{{card.summary}}</p>
            <div class="product-foot">
              <span>库存 <strong>{{fmt(card.available)}}</strong></span>
              <button class="apply" :disabled="!mayApply(card)||loading" @click="start(card)">{{multi&&mayApply(card)?(checked.has(card.key)?'已选择':'勾选'):buttonLabel(card)}}</button>
            </div>
          </article>
        </div>
        <section v-else-if="ready" class="shop-empty">
          <img src="/stickers/hello.webp" alt=""/>
          <h2>{{items.length?'没有匹配的货品':'暂无上架货品'}}</h2>
          <p v-if="adminPreview&&!items.length">在「上架管理」中开启「上架展示」并保存后，货品会出现在这里。</p>
          <button v-if="items.length" class="apply" @click="resetFilter">清除筛选</button>
        </section>
      </template>
    </main>
    <div v-if="multi&&!denied" class="order-bar">
      <b>已选 {{checked.size}} 款</b>
      <button class="apply" :disabled="!draft.length||loading" @click="selecting=true">确定选定</button>
    </div>

    <el-dialog :append-to-body="adminPreview" :model-value="!!preview" :width="phonePreview?'366px':'530px'" title="商品详情" align-center @close="preview=null">
      <template v-if="preview">
        <div class="zoom-image">
          <img v-if="images[picture]" :src="images[picture]" :alt="preview.title"/>
          <span v-else>{{picture?'图片暂未加载':'暂无图片'}}</span>
        </div>
        <h3 class="zoom-name">{{preview.title}}</h3>
        <VariantPicker v-if="preview.variants.length>1" :group="preview" :picks="picks" @pick="pick"/>
        <p class="picked-info" v-if="variant">{{active.axes.length?labelOf(variant)+' · ':''}}{{mayApply(variant)?'可申领 '+fmt(variant.available):buttonLabel(variant)}}</p>
        <div class="product-foot"><span>{{variant?'选中库存':'可用合计'}} <strong>{{fmt(pool.reduce((n,i)=>n+(i.enabled?i.available:0),0))}}</strong></span>
          <button class="apply" :disabled="!pool.some(mayApply)||loading" @click="start(preview)">{{variant?buttonLabel(variant):!pool.some(mayApply)?buttonLabel(preview):'选择规格申领'}}</button>
        </div>
      </template>
    </el-dialog>

    <el-dialog :append-to-body="adminPreview" :model-value="!!selecting" :title="adminPreview?'申领单预览':'填写申领单'" :width="phonePreview?'366px':'540px'" align-center
      :show-close="!submitting" :close-on-click-modal="false" :close-on-press-escape="!submitting" @close="selecting=false">
      <form v-if="selecting" class="request-form" @submit.prevent="submit">
        <div class="order-summary"><b>共 {{checked.size}} 款 · {{total}} 件</b><button type="button" :disabled="submitting" @click="addMore">＋ 继续选商品</button></div>
        <section class="order-item" v-for="({line,group,item,stale,photo},index) in lines" :key="line.uid">
          <div class="selection">
            <img v-if="images[photo]" :src="images[photo]" alt=""/>
            <div><b>{{line.title}}</b>
              <p v-if="stale" class="form-error">商品已变化，请重新选择或移除</p>
              <p v-else-if="item">{{labelOf(item)}} · {{mayApply(item)?'可申领 '+fmt(item.available):buttonLabel(item)}}</p>
              <p v-else>请选择商品规格</p>
            </div>
            <button type="button" :disabled="submitting" @click="removeLine(index)">移除</button>
          </div>
          <VariantPicker v-if="group?.variants.length>1" :group="group" :picks="line.picks" request :locked="submitting"
            @pick="(k,v)=>setOptions(line,group,pickOptions(group,line.picks,k,v))"/>
          <label class="amount">申领数量
            <el-input-number v-model="line.qty" :disabled="submitting" :min="1" :max="100000000" step-strictly inputmode="numeric"/>
          </label>
          <button type="button" v-if="group?.variants.filter(mayApply).length>1" :disabled="submitting"
            @click="addLine(group,pickOptions(group),index+1)">＋ 同款再加一个规格</button>
        </section>
        <small v-if="draft.length>1">相同规格的数量将合并，整单一起审批和发放。</small>
        <div class="person-fields">
          <label>姓名<el-input v-model="form.applicant" :disabled="adminPreview||submitting" maxlength="40" placeholder="请输入姓名" autocomplete="off"/></label>
          <label>部门<el-input v-model="form.department" :disabled="adminPreview||submitting" maxlength="60" placeholder="请输入部门" autocomplete="off"/></label>
        </div>
        <label>申领原因<el-input v-model="form.reason" type="textarea" :disabled="adminPreview||submitting" :rows="2" maxlength="200" show-word-limit placeholder="请简要说明用途"/></label>
        <p class="form-hint">{{adminPreview?'仅供预览，无法提交申领。':'管理员审批通过后预留库存，发放时确认出库。'}}</p>
        <p v-if="formError" role="alert" class="form-error">{{formError}}</p>
        <button class="apply submit" type="submit" :disabled="adminPreview||submitting||loading||!draft.length">{{submitting?'提交中…':'提交申领'}}</button>
      </form>
    </el-dialog>

    <el-dialog :model-value="!!applied" title="申领结果" width="390px" align-center @close="applied=null">
      <div v-if="applied" class="shop-success">
        <Check/><h2>申领单已提交</h2>
        <p v-for="(l,i) in applied.lines||[applied]" :key="i">{{l.item_name}} × {{l.quantity}}</p>
        <p>单号 #{{applied.id}} · {{shopStates[applied.status]}}</p>
        <p v-if="!savedLocally" class="form-error">当前浏览器无法保存记录，请记下单号。</p>
        <div><button class="apply secondary" @click="showRecords">我的申领</button><button class="apply" @click="applied=null">继续浏览</button></div>
      </div>
    </el-dialog>

    <el-dialog v-model="recordOpen" title="我的申领" width="460px" align-center>
      <div class="my-requests">
        <p>仅显示此浏览器提交的最近 100 份申领单。</p>
        <p v-if="recordBusy">正在查询…</p>
        <p v-else-if="recordError" class="form-error">{{recordError}} <button @click="showRecords">重试</button></p>
        <p v-else-if="!records.length" class="nothing">暂无申领记录</p>
        <section v-for="r in records" :key="r.id">
          <div><span>#{{r.id}} · {{when(r.created_at).slice(0,16)}}</span><b :class="r.status">{{shopStates[r.status]}}</b></div>
          <strong v-for="(l,i) in r.lines||[r]" :key="i">{{l.item_name}} × {{l.quantity}}</strong>
        </section>
      </div>
    </el-dialog>
  </div>
</template>
<style scoped src="../styles/shop.css"></style>
