<script setup>
import { computed, reactive, ref, onMounted, watch } from 'vue'
import { useRoute,useRouter } from 'vue-router'
import { Picture, Search, Upload } from '@element-plus/icons-vue'
import { api, report } from '../api/client.js'
import { useStock } from '../api/useStock.js'
import { compressPicture, useShopImages } from '../api/shopImages.js'
import { fmt } from '../domain.js'
import { matchesShop, shopCategories } from '../shop.js'
import ShopShare from '../components/ShopShare.vue'
import ShopInbox from '../components/ShopInbox.vue'

const route=useRoute(), router=useRouter()
const tab=ref(route.query.item?'goods':'inbox'), pending=ref(null)
const inbox=ref(null)
const {all,enabled,loading,failed,load}=useStock()
const {images,failed:photoError,fetchImages}=useShopImages()
const listed=computed(()=>enabled.value.filter(i=>i.shop_listed))
const categories=computed(()=>[...new Set([...shopCategories,...all.value.map(i=>i.shop_category).filter(Boolean)])])
const filter=reactive({category:'',state:'',keyword:''})
const filtered=computed(()=>all.value.filter(i=>
  (!filter.category || i.shop_category===filter.category) && matchesShop(i,filter.keyword,true)
  && (!filter.state || (filter.state==='listed' && i.shop_listed) || (filter.state==='hidden' && !i.shop_listed)
    || (filter.state==='paused' && i.shop_listed && !i.shop_enabled) || (filter.state==='missing' && !i.image_key)))
    .sort((a,b)=>Number(b.shop_listed)-Number(a.shop_listed)||a.shop_order-b.shop_order||a.id-b.id))
const page=ref(1), pageSize=20
const rows=computed(()=>filtered.value.slice((page.value-1)*pageSize,page.value*pageSize))
const editor=ref(false), busy=ref(false), converting=ref(false), form=reactive({}), uploader=ref(null)
const photo=computed(()=>form.image===undefined?images[form.image_key]:form.image)
watch(filter,()=>page.value=1)
watch(filtered,items=>page.value=Math.min(page.value,Math.ceil(items.length/pageSize)||1))
watch([rows,tab],()=>{if(tab.value==='goods')fetchImages(rows.value)})
watch(all,value=>{
  if(!route.query.item||!value.length)return
  const row=value.find(i=>i.id===Number(route.query.item))
  if(row){filter.keyword=row.sku;open(row)}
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
async function pick(e){
  const file=e.target.files?.[0]
  e.target.value=''
  if(!file)return
  converting.value=true
  try {form.image=await compressPicture(file)}
  catch(error){report(error)}
  finally {converting.value=false}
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
      <ShopShare/>
    </div>
    <section class="data-panel">
      <nav aria-label="橱窗管理" class="admin-tabs">
        <button :aria-pressed="tab==='inbox'" @click="changeTab('inbox')">申领处理 <span v-if="pending">待审批 {{pending}}</span></button>
        <button :aria-pressed="tab==='goods'" @click="changeTab('goods')">上架管理 <span>{{listed.length}} 个规格</span></button>
      </nav>
      <ShopInbox ref="inbox" v-show="tab==='inbox'" @count="pending=$event" @updated="load"/>
      <div v-if="tab==='goods'">
        <div class="filters">
          <el-input v-model="filter.keyword" :prefix-icon="Search" placeholder="搜索名称、编码、颜色或尺码" clearable/>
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
            <thead><tr><th>货品 / 编码</th><th>橱窗分类</th><th>可用库存</th><th>申领预留</th><th>上架状态</th><th>操作</th></tr></thead>
            <tbody><tr v-for="i in rows" :key="i.id">
              <td><button class="goods-cell name-link" @click="open(i)">
                <img v-if="images[i.image_key]" :src="images[i.image_key]" alt=""/><span v-else class="thumb"><Picture/></span>
                <span>{{i.name}}<small>{{i.sku}}</small></span></button></td>
              <td>{{i.shop_category}}</td><td><b>{{fmt(i.available)}}</b> {{i.unit}}</td><td>{{fmt(i.shop_reserved)}}</td>
              <td><span :class="{visible:i.shop_listed}">{{!i.active?'已停用':i.shop_listed?'已上架':'未上架'}}</span>
                <small v-if="i.shop_listed">{{!i.shop_enabled?'暂停申领':i.available>0?'允许申领':'已领完'}}</small></td>
              <td><button class="name-link" @click="open(i)">图片与设置</button></td>
            </tr></tbody>
          </table>
          <p v-if="!rows.length&&!loading" class="empty-panel">没有符合条件的货品</p>
        </div>
        <el-pagination v-if="filtered.length>pageSize" v-model:current-page="page" :total="filtered.length" :page-size="pageSize" layout="prev,pager,next"/>
      </div>
    </section>

    <el-dialog v-model="editor" title="图片与橱窗设置" width="460px" align-center :close-on-click-modal="false" :show-close="!busy&&!converting" :close-on-press-escape="!busy&&!converting">
      <h3>{{form.name}}</h3>
      <p class="admin-hint">{{form.sku}} · 可用 {{form.available}} {{form.unit}}</p>
      <div class="photo-row">
        <img v-if="photo" :src="photo" alt="货品图片预览"/><span v-else>{{form.image_key&&form.image===undefined?'图片加载中':'暂无图片'}}</span>
        <div><input ref="uploader" type="file" hidden accept="image/jpeg,image/webp,image/png" @change="pick"/>
          <el-button :icon="Upload" :loading="converting" :disabled="busy" @click="uploader.click()">{{photo?'更换图片':'上传图片'}}</el-button>
          <el-button v-if="photo" link type="danger" :disabled="busy||converting" @click="form.image=null">移除</el-button>
          <p class="admin-hint">支持 JPG、PNG 和 WebP，上传时自动压缩。</p>
        </div>
      </div>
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
.admin-tabs {display:flex;gap:28px;border-bottom:1px solid var(--line);margin-bottom:20px;flex-wrap:wrap}
.admin-tabs button {font-weight:600;font-size:16px;border-bottom:3px solid transparent;padding:4px 0 12px}
.admin-tabs button[aria-pressed=true] {color:var(--primary);border-color:var(--primary)}
.admin-tabs span {font-size:12px;background:#edf4ff;color:#1453b4;padding:3px 7px;display:inline-block;border-radius:8px}
.showcase .filters {margin:0 0 16px}
.filters .el-input {width:280px}
.filters .el-select {width:155px}
.goods-cell {display:flex;align-items:center;gap:12px;min-width:200px;text-align:left}
.goods-cell img,.thumb,.photo-row>img,.photo-row>span {width:48px;height:46px;flex:none;object-fit:contain;background:#f2f7ff;border-radius:7px;color:#7190bd;display:grid;place-items:center}
.visible {color:var(--green)}
.admin-hint {color:var(--muted);font-size:13px;line-height:1.6;margin-top:6px}
.photo-row,.switches {display:flex;align-items:center;gap:22px}
.photo-row {margin:18px 0}
.photo-row>img,.photo-row>span {width:114px;height:100px}
.photo-row .el-button {margin-right:10px}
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
  .photo-row {gap:10px}
  .photo-row>img,.photo-row>span {width:84px;height:84px}
}
</style>
