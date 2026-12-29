<script setup>
import { groupProducts } from '../products.js'
import ProductSettings from '../components/ProductSettings.vue'
import VariantList from '../components/VariantList.vue'
import { computed, defineAsyncComponent, reactive, ref, onMounted, watch } from 'vue'
import { useRoute,useRouter } from 'vue-router'
import { Picture, Search, View, Monitor, Iphone, Close } from '@element-plus/icons-vue'
import { api, report } from '../api/client.js'
import { useStock } from '../api/useStock.js'
import { useShopImages } from '../api/shopImages.js'
import { fmt } from '../domain.js'
import { matchesShop, shopCategories } from '../shop.js'
import ItemPhoto from '../components/ItemPhoto.vue'
import ShopShare from '../components/ShopShare.vue'
import ShopInbox from '../components/ShopInbox.vue'

const route=useRoute(), router=useRouter()
const ShopView=defineAsyncComponent(()=>import('./ShopView.vue'))
const previewing=computed(()=>route.query.preview==='1'&&!route.query.item)
const phone=ref(false)
function showPreview(){
  router.push({path:route.path,query:{...route.query,preview:'1'}})
}
function closePreview(){
  const query={...route.query}
  delete query.preview
  router.replace({path:route.path,query})
}
const tab=ref(route.query.item?'goods':'inbox'), pending=ref(null)
const inbox=ref(null)
const {all:stock,loading,failed,load}=useStock()
const all=computed(()=>stock.value.filter(i=>!i.private_owner_id))
const {images,failed:photoError,fetchImages}=useShopImages()
const listed=computed(()=>all.value.filter(i=>i.active&&i.shop_listed))
const listedCount=computed(()=>groupProducts(listed.value,'shop_category').length)
const categories=computed(()=>[...new Set([...shopCategories,...all.value.map(i=>i.shop_category).filter(Boolean)])])
const filter=reactive({category:'',state:'',keyword:''})
const filtered=computed(()=>all.value.filter(i=>
  (!filter.category || i.shop_category===filter.category) && matchesShop(i,filter.keyword)
  && (!filter.state || (filter.state==='listed' && i.shop_listed) || (filter.state==='hidden' && !i.shop_listed)
    || (filter.state==='paused' && i.shop_listed && !i.shop_enabled) || (filter.state==='missing' && !i.image_key)))
    .sort((a,b)=>Number(b.shop_listed)-Number(a.shop_listed)||a.shop_order-b.shop_order||a.id-b.id))
const page=ref(1), pageSize=20
const products=computed(()=>groupProducts(filtered.value,'shop_category'))
const settings=ref()
const families=computed(()=>new Map(groupProducts(all.value,'shop_category').flatMap(g=>g.variants.map(v=>[v.id,g]))))
function configure(item){
  const family=families.value.get(item.id??item.variants[0].id)
  fetchImages(family.variants)
  settings.value.open(family)
}
const openedKey=ref(null)
const opened=computed(()=>products.value.find(g=>g.key===openedKey.value))
const pageGroups=computed(()=>products.value.slice((page.value-1)*pageSize,page.value*pageSize))
const rows=computed(()=>pageGroups.value.flatMap(g=>g.variants))
const listing=computed(()=>pageGroups.value.map(g=>g.variants.length===1?g.variants[0]:g))
const editor=ref(false), busy=ref(false), converting=ref(false), form=reactive({})
watch(filter,()=>page.value=1)
watch(products,items=>page.value=Math.min(page.value,Math.ceil(items.length/pageSize)||1))
watch([rows,tab],()=>{if(tab.value==='goods')fetchImages(rows.value)})
watch(all,value=>{
  if(!route.query.item||!value.length)return
  const row=value.find(i=>i.id===Number(route.query.item))
  if(row){filter.keyword=row.name;open(row)}
  router.replace({path:'/admin/showcase',query:{tab:'goods'}})
})
onMounted(()=>{if(route.query.tab==='goods')tab.value='goods'})
function changeTab(next){
  if(tab.value===next)return
  tab.value=next
  router.replace({path:'/admin/showcase',query:next==='goods'?{tab:'goods'}:{}})
  if(next==='inbox')inbox.value?.load()
}
function open(row){
  Object.assign(form,{...row,listed:row.shop_listed,enabled:row.shop_enabled,category:row.shop_category,image:undefined})
  editor.value=true
}
async function save(){
  if(busy.value||converting.value)return
  if(!form.category?.trim()||form.category.trim()==='全部'||form.category.trim().length>20)return ElMessage.warning('请填写 1 至 20 字的橱窗分类')
  busy.value=true
  try{
    const {data}=await api.post('/inventory/shop/configure',{itemId:form.id,revision:form.revision,
      category:form.category.trim(),enabled:form.enabled,listed:form.listed,image:form.image})
    if(data.image_key&&form.image)images[data.image_key]=form.image
    editor.value=false
    ElMessage.success('已保存图片和橱窗设置')
    await load()
  } catch(e) {
    report(e)
    if(e.response?.status===409)await load()
  } finally {busy.value=false}
}
</script>

<template>
  <div class="showcase">
    <div class="page-heading">
      <div><h1>文创橱窗</h1><p>审批通过后预留，发放时确认出库。</p></div>
      <div class="showcase-actions">
        <el-button type="primary" plain :icon="View" @click="showPreview">橱窗预览</el-button>
        <ShopShare @preview="showPreview"/>
      </div>
    </div>
    <section class="data-panel">
      <nav aria-label="橱窗管理" class="admin-tabs">
        <button :aria-pressed="tab==='inbox'" @click="changeTab('inbox')">申领处理 <span v-if="pending">待审批 {{pending}}</span></button>
        <button :aria-pressed="tab==='goods'" @click="changeTab('goods')">上架管理 <span>{{listedCount}} 款 · {{listed.length}} 个规格</span></button>
      </nav>
      <ShopInbox ref="inbox" v-show="tab==='inbox'" @count="pending=$event" @updated="load"/>
      <div v-if="tab==='goods'">
        <div class="filters">
          <el-input v-model="filter.keyword" :prefix-icon="Search" placeholder="搜索名称、颜色或尺码" clearable/>
          <el-select v-model="filter.category" clearable aria-label="橱窗分类" placeholder="全部分类">
            <el-option v-for="c in categories" :key="c" :label="c" :value="c"/>
          </el-select>
          <el-select v-model="filter.state" clearable aria-label="上架状态" placeholder="全部状态">
            <el-option v-for="[k,v] in Object.entries({listed:'已上架',hidden:'未上架',paused:'暂停申领',missing:'缺少图片'})" :key="k" :label="v" :value="k"/>
          </el-select>
        </div>
        <p v-if="photoError" class="minus">部分图片加载失败 <button @click="fetchImages(rows)">重新加载</button></p>
        <div v-if="failed" class="empty-panel">{{failed}} <el-button @click="load">重试</el-button></div>
        <div v-else class="table-wrap listing-table" v-loading="loading">
          <table class="simple-table">
            <thead><tr><th>货品名称</th><th>橱窗分类</th><th>可用库存</th><th>申领预留</th><th>上架状态</th><th>操作</th></tr></thead>
            <tbody><tr v-for="i in listing" :key="i.key??i.id">
              <template v-if="i.variants">
                <td><button class="goods-cell name-link" @click="openedKey=i.key">
                  <img v-if="images[i.image_key]" :src="images[i.image_key]" alt=""><span v-else class="thumb"><Picture/></span>
                  <span>{{i.title}}<small>{{i.summary}}</small></span></button></td>
                <td>{{i.category}}</td><td><b>{{fmt(i.available)}}</b></td><td>{{fmt(i.shop_reserved)}}</td>
                <td><span :class="{visible:i.listed}">{{!i.listed?'未上架':i.listed===i.variants.length?'已上架':'部分上架'}}</span>
                  <small>{{i.listed}} / {{i.variants.length}} 个规格</small></td>
                <td><button class="name-link" @click="configure(i)">统一设置</button> <button class="name-link" @click="openedKey=i.key">管理规格</button></td>
              </template>
              <template v-else>
              <td><button class="goods-cell name-link" @click="open(i)">
                <img v-if="images[i.image_key]" :src="images[i.image_key]" alt=""/><span v-else class="thumb"><Picture/></span>
                <span>{{i.name}}</span></button></td>
              <td>{{i.shop_category}}</td><td><b>{{fmt(i.available)}}</b></td><td>{{fmt(i.shop_reserved)}}</td>
              <td><span :class="{visible:i.shop_listed}">{{!i.active?'已停用':i.shop_listed?'已上架':'未上架'}}</span>
                <small v-if="i.shop_listed">{{!i.shop_enabled?'暂停申领':i.available>0?'允许申领':'已领完'}}</small></td>
              <td><button v-if="families.get(i.id)?.variants.length>1" class="name-link" @click="configure(i)">统一设置</button> <button class="name-link" @click="open(i)">图片与设置</button></td>
              </template>
            </tr></tbody>
          </table>
          <p v-if="!rows.length&&!loading" class="empty-panel">没有符合条件的货品</p>
        </div>
        <el-pagination v-if="products.length>pageSize" v-model:current-page="page" :total="products.length" :page-size="pageSize" layout="prev,pager,next"/>
      </div>
    </section>

    <el-dialog :model-value="previewing" class="catalog-preview" title="橱窗预览" :show-close="false"
      fullscreen append-to-body destroy-on-close @close="previewing&&closePreview()" @closed="phone=false">
      <template #header="{titleId}">
        <div class="preview-tools">
          <div class="preview-title">
            <View/><h2 :id="titleId">橱窗预览</h2>
            <span>仅供预览，无法提交申领</span><span class="read-only">只读</span>
          </div>
          <div class="preview-width" role="group" aria-label="预览宽度">
            <button :aria-pressed="!phone" @click="phone=false"><Monitor/>电脑</button>
            <button :aria-pressed="phone" @click="phone=true"><Iphone/>手机</button>
          </div>
          <button class="preview-exit" @click="closePreview"><Close/>退出预览</button>
        </div>
      </template>
      <div class="preview-stage" :class="{phone}">
        <ShopView admin-preview :phone-preview="phone"/>
      </div>
    </el-dialog>

    <ProductSettings ref="settings" :images="images" @saved="load"/>
    <VariantList :group="opened" shop :images="images" @close="openedKey=null" @edit="open"/>
    <el-dialog v-model="editor" title="图片与橱窗设置" width="460px" destroy-on-close @closed="!editor&&(form.image=undefined)" align-center :close-on-click-modal="false" :show-close="!busy&&!converting" :close-on-press-escape="!busy&&!converting">
      <h3>{{form.name}}</h3>
      <p class="admin-hint">可用 {{form.available}}</p>
      <ItemPhoto class="showcase-photo" v-model="form.image" :current="images[form.image_key]" :has-image="!!form.image_key"
        :failed="photoError" :disabled="busy" @processing="converting=$event"/>
      <el-form label-position="top" @submit.prevent>
        <el-form-item label="橱窗分类">
          <el-select v-model="form.category" filterable allow-create default-first-option placeholder="选择分类或输入新分类">
            <el-option v-for="c in categories" :key="c" :label="c" :value="c"/>
          </el-select>
        </el-form-item>
        <div class="switches">
          <el-switch v-model="form.listed" :disabled="!form.active" aria-label="上架展示" active-text="上架展示"/>
          <el-switch v-model="form.enabled" aria-label="允许申领" active-text="允许申领"/>
        </div>
      </el-form>
      <p class="admin-hint">仅已上架且有可用库存的货品可接受申领。暂停申领或下架后，已通过的预留仍需发放或撤销。</p>
      <template #footer><el-button :disabled="busy||converting" @click="editor=false">取消</el-button>
        <el-button type="primary" :loading="busy" :disabled="converting" @click="save">保存设置</el-button></template>
    </el-dialog>
  </div>
</template>
<style scoped>
.showcase .showcase-actions {display:flex;gap:10px;align-items:center}
:global(.el-dialog.catalog-preview) {width:100%;max-width:none;height:100dvh;display:flex;flex-direction:column;margin:0;padding:0;border-radius:0;overflow:hidden}
:global(.catalog-preview>.el-dialog__header) {padding:0;margin:0}
:global(.catalog-preview>.el-dialog__body) {flex:1;min-height:0;overflow:hidden}
.preview-title,.preview-width,.preview-tools button {display:flex;align-items:center}
.preview-tools {display:grid;align-items:center;grid-template-columns:1fr auto 1fr;gap:14px;padding:10px clamp(14px,2vw,38px);color:#fff;background:#102c5d}
.preview-title {gap:9px}
.preview-title>svg {width:21px;height:21px;flex:none}
.preview-title h2 {font-size:17px;white-space:nowrap;color:inherit}
.preview-title span {font-size:13px;font-weight:400;color:#d5e6ff;margin-left:6px}
.preview-title .read-only {display:none}
.preview-tools button {gap:6px;justify-content:center;min-height:34px;padding:0 13px;border-radius:7px;font-size:14px}
.preview-tools button svg {width:17px;height:17px}
.preview-tools button:focus-visible {outline:2px solid #93d9ff;outline-offset:2px}
.preview-width {background:#092148;border-radius:10px;padding:3px;gap:3px}
.preview-width button {color:#ccdfff}
.preview-width [aria-pressed=true] {background:white;color:#174ec0}
.preview-exit {justify-self:end;background:#ffffff14;border:1px solid #ffffff40}
.preview-exit:hover {background:#ffffff24}
.preview-stage {height:100%;display:flex;justify-content:center;background:#dce7f6}
.preview-stage :deep(.shop) {width:100%;height:100%;min-height:0;overflow:auto;overscroll-behavior:contain;scrollbar-width:thin}
@media(min-width:811px){
  .preview-stage.phone {padding:16px 0}
  .preview-stage.phone :deep(.shop) {width:390px;max-height:844px;border-radius:18px;box-shadow:0 12px 34px #102e5826;align-self:center}
}
@media(max-width:1060px){.preview-title span {display:none}}
@media(max-width:810px){
  .preview-tools {grid-template-columns:1fr auto;gap:8px;padding:8px 12px}
  .preview-width {display:none}
  .preview-title {gap:5px}
  .preview-title h2 {font-size:16px}
  .preview-title span {display:block;font-size:12px}
  .preview-tools button {font-size:13px;padding:0 9px}
}
@media(max-width:470px){
  .preview-title span {display:none}
  .preview-title .read-only {display:block;margin-left:3px}
}
@media(max-width:530px){
  .showcase .page-heading>div:has(h1),.showcase .page-heading>.showcase-actions {flex-basis:100%}
  .showcase-actions :deep(.el-button) {flex:1}
}
.admin-tabs {display:flex;gap:28px;border-bottom:1px solid var(--line);margin-bottom:20px;flex-wrap:wrap}
.admin-tabs button {font-weight:600;font-size:16px;border-bottom:3px solid transparent;padding:4px 0 12px}
.admin-tabs button[aria-pressed=true] {color:var(--primary);border-color:var(--primary)}
.admin-tabs span {font-size:12px;background:#edf4ff;color:#1453b4;padding:3px 7px;display:inline-block;border-radius:8px}
.showcase .filters {margin:0 0 16px}
.filters .el-input {width:280px}
.filters .el-select {width:155px}
.goods-cell {display:flex;align-items:center;gap:12px;min-width:200px;text-align:left}
.goods-cell img,.thumb {width:48px;height:46px;flex:none;object-fit:contain;background:#f2f7ff;border-radius:7px;color:#7190bd;display:grid;place-items:center}
.visible {color:var(--green)}
.admin-hint {color:var(--muted);font-size:13px;line-height:1.6;margin-top:6px}
.switches {display:flex;align-items:center;gap:22px}
.showcase-photo {margin:18px 0}
@media(max-width:680px){
  .admin-tabs {gap:16px;align-items:stretch}
  .showcase .page-heading {padding:10px 0 16px;gap:8px}
  .showcase .page-heading>div:has(h1) {min-width:0;flex:1}
  .showcase .page-heading h1+p {font-size:12px}
  .listing-table .simple-table,.listing-table tbody {display:block}
  .listing-table thead {display:none}
  .listing-table tr {display:grid;grid-template-columns:1fr 1fr 1fr;gap:10px 5px;align-items:center;border-bottom:1px solid var(--line);padding:14px 0}
  .listing-table td {padding:0;border:0;white-space:normal;max-width:none;min-width:0;overflow-wrap:anywhere}
  .listing-table .goods-cell {min-width:0;overflow-wrap:anywhere;font-size:14px;line-height:1.4;gap:8px}
  .listing-table td:nth-child(1) {grid-area:1/1/2/3}
  .listing-table td:nth-child(2) {grid-area:2/1;color:var(--muted);font-size:12px}
  .listing-table td:nth-child(3),.listing-table td:nth-child(4) {font-size:12px;grid-area:2/2}
  .listing-table td:nth-child(3)::before {content:'可用 ';color:var(--muted)}
  .listing-table td:nth-child(4) {grid-area:3/2}
  .listing-table td:nth-child(4)::before {content:'申领预留 ';color:var(--muted)}
  .listing-table td:nth-child(5) {text-align:right;grid-area:1/3}
  .listing-table td:nth-child(6) {grid-area:2/3/4/4;text-align:right}
  .listing-table td:nth-child(6) button {padding:9px 7px;background:#eef5ff;border-radius:8px;font-size:13px}
  .admin-tabs button {font-size:14px}
  .admin-tabs span {margin-left:2px;padding:2px 4px;font-size:11px}
  .filters .el-input {width:100%}
  .filters .el-select {width:calc(50% - 6px)}
}
</style>
