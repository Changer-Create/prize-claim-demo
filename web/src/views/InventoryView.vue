<script setup>
import { groupProducts, partsOf, productName, variantKey } from '../products.js'
import ProductSettings from '../components/ProductSettings.vue'
import VariantList from '../components/VariantList.vue'
import { computed, reactive, ref, onMounted, watch } from 'vue'
import { useRoute,useRouter } from 'vue-router'
import { Download, Picture, Plus, Search, Upload, BottomLeft, TopRight } from '@element-plus/icons-vue'
import { api,report,user } from '../api/client.js'
import { useShopImages } from '../api/shopImages.js'
import { useStock } from '../api/useStock.js'
import { fmt,filterItems,when,stateName } from '../domain.js'
import { exportBook,exportInventory,readBook,stockRows,inventoryColumns } from '../api/excel.js'
import { photoKeys } from '../gallery.js'
import ItemPhoto from '../components/ItemPhoto.vue'
import StockMove from '../components/StockMove.vue'

const route=useRoute(), router=useRouter()
const {all,enabled,loading,failed,load}=useStock()
const filter=reactive({text:'',mode:'',category:''})
const categories=computed(()=>[...new Set(all.value.map(i=>i.category).filter(Boolean))].sort())
const filtered=computed(()=>filterItems(all.value,filter))
const page=ref(1),pageSize=20
const products=computed(()=>groupProducts(filtered.value,'category'))
const settings=ref()
const families=computed(()=>new Map(groupProducts(all.value,'category').flatMap(g=>g.variants.map(v=>[v.id,g]))))
function configure(item){
  const family=families.value.get(item.id??item.variants[0].id)
  fetchImages([...family.variants,...rows.value])
  settings.value.open(family)
}
const openedKey=ref(null)
const opened=computed(()=>products.value.find(g=>g.key===openedKey.value))
const pageGroups=computed(()=>products.value.slice((page.value-1)*pageSize,page.value*pageSize))
const rows=computed(()=>pageGroups.value.flatMap(g=>g.variants))
const listing=computed(()=>pageGroups.value.map(g=>g.variants.length===1?g.variants[0]:g))
const {images,failed:photoError,fetchImages}=useShopImages()
function editListing(item){router.push({path:'/admin/showcase',query:{item:item.id}})}
const selection=ref([])
const selected=computed(()=>enabled.value.filter(i=>selection.value.includes(i.id)))
const onPage=computed(()=>rows.value.filter(i=>i.active).map(i=>i.id))
const checked=computed(()=>onPage.value.filter(id=>selection.value.includes(id)).length)
function togglePage(add){
  selection.value=add?[...new Set([...selection.value,...onPage.value])]:selection.value.filter(id=>!onPage.value.includes(id))
}
function toggleGroup(g,add){
  const ids=g.variants.map(v=>v.id)
  selection.value=add?[...new Set([...selection.value,...ids])]:selection.value.filter(id=>!ids.includes(id))
}
function addOption(g){
  movement.value.open('NEW',[{name:g.title,category:g.category,for_prize:g.variants.every(v=>v.for_prize)}])
}
function toggleOne(id,add){
  selection.value=add?[...selection.value,id]:selection.value.filter(n=>n!==id)
}
function saved(mode){
  selection.value=[]
  if(mode==='NEW')Object.assign(filter,{text:'',category:'',mode:''})
  load()
}
const movement=ref(),form=reactive({}),editing=ref(false),busy=ref(false)
const converting=ref(false)
const importing=ref(false),importRows=ref([]),importRequest=ref(''),upload=ref()
const detail=ref(null),drawer=ref(false)
const shownItems=computed(()=>drawer.value&&detail.value?[detail.value.item,...rows.value]:rows.value)
watch(shownItems,v=>fetchImages(v))
const filters=[['','全部在用'],['empty','暂无可用'],['reserved','有预留'],['prizes','可作奖品'],['regular','仅日常使用'],['inactive','已停用']]
if(user().role==='SUPER_ADMIN') filters.push(['private','仅自己可见'],['shared','共享库存'])
watch(()=>route.query.mode,value=>{
  // Older overview bookmarks used "low". Returning via the sidebar clears the URL filter.
  const mode=value==='low'?'empty':value
  filter.mode=filters.some(([key])=>key===mode)?mode:''
},{immediate:true})
watch(filter,()=>{page.value=1;selection.value=[]})
watch(products,v=>{page.value=Math.min(page.value,Math.ceil(v.length/pageSize)||1)})
onMounted(()=>{
  if(route.query.new) openEditor()
  if(route.query.import) openImport()
  if(route.query.item) view(route.query.item)
  if(route.query.new || route.query.import || route.query.item) router.replace('/admin/inventory')
})
function openEditor(row) {
  if(!row)return movement.value.open('NEW')
  const {id,revision,name,category,note,for_prize,active,on_hand,reserved,shop_reserved,shop_listed,image_key}=row
  Object.assign(form,{id,revision,name,category,note,for_prize,active,on_hand,reserved,shop_reserved,shop_listed,
    private_owner_id:row.private_owner_id,extra_images:row.extra_images,image_key,image:undefined,requestId:crypto.randomUUID()})
  const {title,spec,color,size}=partsOf(row)
  Object.assign(form,{name:title,spec,color,size,original:name,initial:productName({name:title,spec,color,size})})
  editing.value=true
}
async function save(){
  if(busy.value||converting.value) return
  if(!form.name.trim()) return ElMessage.warning('请填写物品名称')
  try {
    busy.value=true
    const {id,revision,category,note,for_prize,active,image,requestId}=form
    const composed=productName(form)
    const name=composed===form.initial?form.original:composed
    if(name.length>100)return ElMessage.warning('名称、规格、颜色和尺码合计不能超过 100 字')
    if(name!==form.original&&all.value.some(i=>i.id!==id&&variantKey(i.name)===variantKey(name)))
      return ElMessage.warning('同款已有相同的规格、颜色和尺码')
    await api.put('/inventory/items/'+id,{revision,name,category,note,for_prize,active,image,requestId})
    ElMessage.success('物品档案已更新')
    editing.value=false
    if(!form.active)filter.mode='inactive'
    else if(filter.mode==='inactive')filter.mode=''
    await load()
  } catch(e) {
    report(e)
    if(e.response?.status===409)await load()
  } finally {busy.value=false}
}
let detailSequence=0
async function view(id) {
  const seq=++detailSequence
  drawer.value=true
  detail.value=null
  try {
    const {data}=await api.get('/inventory/items/'+id)
    if(seq!==detailSequence) return
    if(!data.item) throw new Error('物品不存在')
    detail.value=data
  } catch(e) {if(seq===detailSequence){drawer.value=false;report(e)}}
}
function openImport() {
  importRows.value=[]
  importing.value=true
}
async function chooseFile(event) {
  const file=event.target.files?.[0]
  if(!file) return
  event.target.value=''
  busy.value=true
  importRows.value=[]
  try {
    importRows.value=stockRows(await readBook(file,['物品名称','期初数量']))
    const existing=new Set(all.value.map(i=>variantKey(i.name)))
    for(const row of importRows.value){
      const key=variantKey(row.name)
      if(existing.has(key)){
        importRows.value=[]
        throw new Error('已有相同规格或表内重复：'+row.name)
      }
      existing.add(key)
    }
    importRequest.value=crypto.randomUUID()
  } catch(e) {report(e)} finally {busy.value=false}
}
async function submitImport(){
  if(busy.value || !importRows.value.length) return
  busy.value=true
  try {
    const {data}=await api.post('/inventory/import',{rows:importRows.value,requestId:importRequest.value})
    ElMessage.success('已建立 '+data.imported+' 份档案')
    importing.value=false
    Object.assign(filter,{text:'',category:'',mode:''})
    await load()
  } catch(e) {report(e)} finally {busy.value=false}
}
function template() {
  exportBook('物品建档模板',inventoryColumns,[['示例手提袋','大号','蓝色','','箱包',10,'是','导入前替换示例']]).catch(report)
}
</script>
<template>
  <section>
    <div class="page-heading">
      <h1>物品库存</h1>
      <div class="actions inventory-tools">
        <el-button :icon="Download" :disabled="!filtered.length" @click="exportInventory(filtered).catch(report)">导出</el-button>
        <el-button :icon="Upload" @click="openImport">批量导入</el-button>
        <el-button type="primary" :icon="Plus" @click="openEditor()">新增物品</el-button>
      </div>
    </div>
    <div class="panel content-panel">
      <div class="filters">
        <el-input v-model="filter.text" :prefix-icon="Search" placeholder="搜索名称、颜色、尺码或备注" clearable/>
        <el-select v-model="filter.category" clearable placeholder="所有分类" aria-label="分类"><el-option v-for="cat in categories" :key="cat" :label="cat" :value="cat"/></el-select>
        <el-select v-model="filter.mode" aria-label="筛选物品" placeholder="全部在用"><el-option v-for="[v,label] in filters" :key="v" :label="label" :value="v"/></el-select>
        <span>{{products.length}} 款 · {{filtered.length}} 个规格<template v-if="filter.mode==='private'"> · 实存 {{fmt(filtered.reduce((sum,i)=>sum+i.on_hand,0))}} 件</template></span>
      </div>
      <div v-if="photoError" class="photo-error" role="status">部分图片加载失败 <el-button link type="primary" @click="fetchImages(shownItems)">重试</el-button></div>
      <div v-if="filter.mode!=='inactive' && enabled.length" class="stock-selection">
        <el-checkbox :model-value="!!onPage.length&&checked===onPage.length" :indeterminate="checked>0&&checked<onPage.length" :disabled="!onPage.length" @change="togglePage">本页全选</el-checkbox>
        <span v-if="selected.length">已选 {{selected.length}} 个规格</span>
        <el-button v-if="selected.length" link type="primary" @click="selection=[]">清空选择</el-button>
        <div class="stock-batch-actions">
          <el-button :icon="BottomLeft" @click="movement.open('IN',selected)">批量入库</el-button>
          <el-button type="primary" plain :icon="TopRight" @click="movement.open('OUT',selected)">批量出库</el-button>
        </div>
      </div>
      <el-alert v-if="failed" type="error" :title="failed" :closable="false"/>
      <div v-else v-loading="loading" class="table-wrap stock-table">
        <table class="simple-table">
          <thead><tr><th>物品名称</th><th>分类</th><th>用途</th><th>实存</th><th>预留</th><th>可用</th><th>操作</th></tr></thead>
          <tbody>
            <tr v-for="i in listing" :key="i.key??i.id">
              <template v-if="i.variants">
                <td><div class="stock-pick">
                  <el-checkbox v-if="i.variants[0].active" :model-value="i.variants.every(v=>selection.includes(v.id))"
                    :indeterminate="i.variants.some(v=>selection.includes(v.id))&&!i.variants.every(v=>selection.includes(v.id))"
                    :aria-label="'选择'+i.title+'全部规格'" @change="toggleGroup(i,$event)"/>
                  <button class="stock-photo" :aria-label="'查看'+i.title" @click="openedKey=i.key">
                    <img v-if="images[i.image_key]" :src="images[i.image_key]" alt=""><Picture v-else/>
                  </button>
                  <div><button class="name-link" @click="openedKey=i.key">{{i.title}}</button><small class="group-summary">{{i.summary}}</small></div>
                </div></td>
                <td>{{i.category||'未分类'}}</td>
                <td><span class="chip neutral">{{i.variants[0].private_owner_id?'仅自己可见':!i.variants[0].active?'已停用':i.variants.every(v=>v.for_prize)?'可作奖品':i.variants.some(v=>v.for_prize)?'多种用途':'日常使用'}}</span></td>
                <td>{{fmt(i.on_hand)}}</td><td>{{fmt(i.reserved)}}</td>
                <td><b :class="{minus:!i.available}">{{fmt(i.available)}}</b></td>
                <td class="row-actions"><button class="name-link" @click="configure(i)">统一设置</button> <button :aria-label="i.title+' 管理规格'" @click="openedKey=i.key">管理规格 ({{i.variants.length}})</button></td>
              </template>
              <template v-else>
              <td><div class="stock-pick">
                <el-checkbox v-if="i.active" :model-value="selection.includes(i.id)" :aria-label="'选择'+i.name" @change="toggleOne(i.id,$event)"/>
                <button class="stock-photo" :aria-label="(i.image_key?'编辑图片 ':'上传图片 ')+i.name" :title="i.image_key?'编辑图片':'上传图片'" @click="openEditor(i)">
                  <img v-if="images[i.image_key]" :src="images[i.image_key]" alt=""><Picture v-else/>
                </button>
                <div><button class="name-link" @click="view(i.id)">{{i.name}}</button></div>
              </div></td>
              <td>{{i.category||'未分类'}}</td>
              <td>
                <span v-if="i.private_owner_id" class="chip private-chip">仅自己可见</span>
                <span v-else class="chip" :class="i.active && i.for_prize?'plus':'neutral'">{{!i.active?'已停用':i.for_prize?'可作奖品':'日常使用'}}</span>
              </td>
              <td>{{fmt(i.on_hand)}}</td><td>{{fmt(i.reserved)}}</td>
              <td><b :class="{minus:i.active&&i.available===0}">{{fmt(i.available)}}</b></td>
              <td class="row-actions">
                <template v-if="i.active">
                  <button @click="movement.open('IN',i)">入库</button><button :disabled="i.available===0" @click="movement.open('OUT',i)">出库</button>
                  <button @click="movement.open('COUNT',i)">盘点</button>
                </template>
                <button v-if="i.active&&!i.private_owner_id" @click="addOption({title:i.title,category:i.category,variants:[i]})">新增规格</button>
                <button v-if="families.get(i.id)?.variants.length>1" class="name-link" @click="configure(i)">统一设置</button> <button @click="openEditor(i)">编辑</button><button @click="view(i.id)">详情</button>
              </td>
              </template>
            </tr>
          </tbody>
        </table>
      </div>
      <div v-if="!filtered.length && !failed && !loading" class="no-results">
        <img class="mascot" src="/stickers/check.webp" width="100" height="100" alt="立小麒正在找物品"/>
        <p>{{all.length?'没有符合条件的物品':'暂无物品，先建档并填写实际库存'}}</p>
        <el-button v-if="!all.length" type="primary" @click="openEditor()">新增物品</el-button>
      </div>
      <el-pagination v-if="products.length>pageSize" v-model:current-page="page" :page-size="pageSize" :total="products.length" layout="prev,pager,next"/>
    </div>
    <ProductSettings ref="settings" :images="images" @saved="load"/>
    <VariantList :group="opened" :selection="selection" :images="images" @close="openedKey=null"
      @toggle="toggleOne" @move="(mode,item)=>movement.open(mode,item)" @add="addOption" @edit="openEditor" @detail="view"/>
    <StockMove ref="movement" :items="all" @saved="saved"/>
    <el-dialog v-model="editing" class="stock-editor" title="编辑物品" width="560px" :close-on-click-modal="false" :show-close="!busy&&!converting" :close-on-press-escape="!busy&&!converting" destroy-on-close
      @closed="!editing&&(form.image=undefined)">
      <div class="editor-photo">
        <ItemPhoto v-model="form.image" :current="photoKeys(form).map(k=>images[k])"
          :failed="photoError" :disabled="busy" @processing="converting=$event"/>
        <p v-if="form.shop_listed" class="hint">此物品已上架，保存后图片会同步到文创橱窗。</p>
      </div>
      <el-form label-position="top" :disabled="busy" @submit.prevent>
        <div class="form-row edit-grid">
          <el-form-item label="物品名称" required><el-input v-model="form.name" aria-required="true" maxlength="100" placeholder="同款使用相同的名称"/></el-form-item>
          <el-form-item label="分类"><el-select v-model="form.category" placeholder="选择或输入新分类" filterable allow-create default-first-option clearable><el-option v-for="cat in categories" :key="cat" :label="cat" :value="cat"/></el-select></el-form-item>
          <el-form-item label="使用状态"><el-switch v-model="form.active" :disabled="form.on_hand>0" active-text="在用" inactive-text="停用"/></el-form-item>
          <el-form-item v-if="form.private_owner_id" label="可见范围"><span class="chip private-chip">仅自己可见</span></el-form-item>
          <el-form-item v-else label="可作奖品"><el-switch v-model="form.for_prize" :disabled="!!form.id && form.reserved>(form.shop_reserved||0)" active-text="允许预留"/></el-form-item>
        </div>
        <div class="option-fields">
          <el-form-item label="规格"><el-input v-model="form.spec" placeholder="如男款、500ml"/></el-form-item>
          <el-form-item label="颜色"><el-input v-model="form.color" placeholder="如蓝色"/></el-form-item>
          <el-form-item label="尺码"><el-input v-model="form.size" placeholder="如 XL"/></el-form-item>
        </div>
        <p v-if="form.shop_listed&&productName(form)!==form.initial" class="minus">修改名称或规格后，该规格会自动下架。</p>
        <el-form-item label="备注"><el-input v-model="form.note" type="textarea" :rows="2" maxlength="500" show-word-limit/></el-form-item>
        <p class="hint">停用前需清空实存，历史流水会保留。</p>
      </el-form>
      <template #footer><el-button :disabled="busy||converting" @click="editing=false">取消</el-button><el-button type="primary" :loading="busy" :disabled="converting" @click="save">保存物品</el-button></template>
    </el-dialog>
    <el-dialog v-model="importing" title="批量建立物品档案" width="660px" :close-on-click-modal="false" :show-close="!busy">
      <p class="hint">同款填写相同名称和分类，每行一个规格组合。期初数量将记入流水。名称重复时整批取消。一次最多 1000 行，导入后可点击物品旁的图片按钮补图。</p>
      <div class="actions import-tools"><el-button @click="template">下载模板</el-button><el-button :loading="busy" @click="upload.click()">选择 Excel</el-button>
        <input ref="upload" type="file" hidden accept=".xlsx" @change="chooseFile"/></div>
      <template v-if="importRows.length">
        <p>共 {{importRows.length}} 种，期初数量合计 {{fmt(importRows.reduce((s,r)=>s+r.opening,0))}}，预览前 10 行</p>
        <div class="table-wrap"><table class="simple-table"><thead><tr><th>物品名称</th><th>分类</th><th>期初</th><th>可作奖品</th></tr></thead>
          <tbody><tr v-for="(r,index) in importRows.slice(0,10)" :key="index"><td>{{r.name}}</td><td>{{r.category||'未分类'}}</td><td>{{r.opening}}</td><td>{{r.for_prize?'是':'否'}}</td></tr></tbody></table></div>
      </template>
      <template #footer><el-button :disabled="busy" @click="importing=false">取消</el-button><el-button type="primary" :disabled="!importRows.length" :loading="busy" @click="submitImport">确认导入</el-button></template>
    </el-dialog>
    <el-drawer v-model="drawer" title="物品详情" size="min(480px, 100%)">
      <div v-if="detail" class="detail">
        <el-image v-if="images[detail.item.image_key]" class="detail-image" fit="contain" :src="images[detail.item.image_key]"
          :alt="detail.item.name+'图片预览'" :preview-src-list="photoKeys(detail.item).map(k=>images[k]).filter(Boolean)" preview-teleported hide-on-click-modal :z-index="4000"/>
        <h2>{{detail.item.name}}</h2><p>{{detail.item.category||'未分类'}}</p>
        <p v-if="detail.item.note">{{detail.item.note}}</p>
        <div class="balance-bar"><span>实存 {{detail.item.on_hand}}</span><span>预留 {{detail.item.reserved}}</span><span>可用 {{detail.item.available}}</span></div>
        <el-button type="primary" @click="router.push('/admin/ledger?item='+detail.item.id)">查看全部流水</el-button>
        <p v-if="detail.item.private_owner_id" class="private-note">仅自己可见，不上架橱窗，不参与活动预留。</p>
        <el-button v-else @click="editListing(detail.item)">橱窗设置</el-button>
        <h3>预留去向</h3>
        <div v-for="a in detail.holds" :key="a.id" class="detail-row"><span>{{a.name}} · {{stateName[a.status]}}</span><b>{{a.quantity}}</b></div>
        <div v-for="r in detail.shopHolds" :key="'shop-'+r.id" class="detail-row">
          <span>申领 #{{r.id}} · {{r.department}} · {{r.applicant}}</span><b>{{r.quantity}}</b>
        </div>
        <p v-if="!detail.holds.length&&!detail.shopHolds?.length">暂无预留</p>
        <h3>档案变更</h3>
        <details v-for="c in detail.changes" :key="c.id">
          <summary>{{when(c.created_at)}} · {{c.actor}} {{c.changes.before?'修改':'创建'}}</summary>
          <p v-if="photoKeys(c.changes.before).join()!==photoKeys(c.changes.after).join()">{{c.changes.after.image_key?'更新货品图片':'移除货品图片'}}</p>
          <template v-for="[key,label] in Object.entries({name:'名称',category:'分类',for_prize:'可作奖品',note:'备注',active:'在用',shop_category:'橱窗分类',shop_enabled:'允许申领',shop_listed:'上架展示'})" :key="key">
            <p v-if="c.changes.before?.[key]!==c.changes.after[key]">{{label}}　{{c.changes.before?.[key]??'—'}} → {{c.changes.after[key]}}</p>
          </template>
        </details>
      </div>
      <div v-else v-loading="true" class="no-results"></div>
    </el-drawer>
  </section>
</template>

<style scoped>
.option-fields{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:10px}
.group-summary{display:block;color:var(--muted);margin-top:4px;font-size:13px;white-space:normal}
.private-chip,.private-note {color:#1f499d;background:#eaf2ff}
.detail .private-note {margin-top:14px;border-radius:9px;padding:10px 12px;font-size:14px}
.editor-photo {padding:14px;margin:0 0 18px;background:#f7faff;border-radius:12px}
.editor-photo .hint {margin:8px 0 0}
.photo-error {font-size:13px;color:var(--muted);margin-bottom:10px}
.detail-image {display:block;width:100%;height:184px;border-radius:12px;background:#f5f8fe;margin-bottom:16px}
@media(max-width:620px), (max-height:800px){
  :global(.el-dialog.stock-editor) {display:flex;flex-direction:column;margin:10px auto;max-height:calc(100dvh - 20px)}
  :global(.stock-editor .el-dialog__body) {min-height:0;overflow-y:auto;overscroll-behavior:contain;scrollbar-width:thin;padding:2px}
}
@media(max-width:620px){
  .form-row.edit-grid {grid-template-columns:repeat(2,minmax(0,1fr));column-gap:12px}
  .edit-grid>.el-form-item:nth-child(-n+2) {grid-column:1/-1}
  .edit-grid>.el-form-item {margin-bottom:12px}
  .editor-photo {padding:10px;margin-bottom:12px}
}
.stock-selection,.stock-batch-actions,.stock-pick {display:flex;align-items:center;gap:12px}
.stock-selection {flex-wrap:wrap;margin:0 0 13px;gap:7px 14px;font-size:14px;color:var(--muted)}
.stock-selection .el-checkbox,.stock-pick .el-checkbox {margin:0}
.stock-batch-actions {margin-left:auto;gap:9px}
.stock-photo {flex:none;display:grid;place-items:center;width:40px;height:40px;background:#f1f6ff;border-radius:7px;overflow:hidden;color:#84a0c3}
.stock-photo:hover,.stock-photo:focus-visible {outline:2px solid var(--primary);color:var(--primary)}
.stock-photo svg {width:21px;height:21px}
.stock-photo img {width:40px;height:40px;object-fit:contain}
.stock-pick>div {min-width:0;overflow-wrap:anywhere}
.stock-pick .name-link {text-align:left}
@media(max-width:620px){
  .stock-selection {gap:5px 9px}
  .stock-selection .el-checkbox {font-size:13px}
  .stock-pick {gap:8px}
  .stock-batch-actions {gap:6px}
  .stock-batch-actions .el-button:not(.is-link) {padding-inline:9px}
}
@media(max-width:370px){
  .stock-batch-actions,.inventory-tools {width:100%;justify-content:space-between}
  .stock-batch-actions .el-button {flex:1}
  .inventory-tools .el-button:not(.is-link) {padding-inline:6px}
}
</style>
