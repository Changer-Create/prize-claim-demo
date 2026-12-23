<script setup>
import { computed, reactive, ref, onMounted, watch } from 'vue'
import { useRoute,useRouter } from 'vue-router'
import { Download, Picture, Plus, Search, Upload, BottomLeft, TopRight, ArrowDown, ArrowUp } from '@element-plus/icons-vue'
import { api,report } from '../api/client.js'
import { useShopImages } from '../api/shopImages.js'
import { useStock } from '../api/useStock.js'
import { fmt,isLow,filterItems,when,stateName } from '../domain.js'
import { exportBook,exportInventory,readBook,stockRows,inventoryColumns } from '../api/excel.js'
import StockMove from '../components/StockMove.vue'

const route=useRoute(), router=useRouter()
const {all,enabled,loading,failed,load}=useStock()
const filter=reactive({text:'',mode:route.query.mode||'',category:''})
const categories=computed(()=>[...new Set(all.value.map(i=>i.category).filter(Boolean))].sort())
const filtered=computed(()=>filterItems(all.value,filter))
const page=ref(1),pageSize=20
const rows=computed(()=>filtered.value.slice((page.value-1)*pageSize,page.value*pageSize))
const {images,fetchImages}=useShopImages()
watch(rows,v=>fetchImages(v))
function editListing(item){router.push({path:'/admin/showcase',query:{item:item.id}})}
const selection=ref([])
const selected=computed(()=>enabled.value.filter(i=>selection.value.includes(i.id)))
const onPage=computed(()=>rows.value.filter(i=>i.active).map(i=>i.id))
const checked=computed(()=>onPage.value.filter(id=>selection.value.includes(id)).length)
function togglePage(add){
  selection.value=add?[...new Set([...selection.value,...onPage.value])]:selection.value.filter(id=>!onPage.value.includes(id))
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
const editMore=ref(false)
const importing=ref(false),importRows=ref([]),importRequest=ref(''),upload=ref()
const detail=ref(null),drawer=ref(false)
const filters=[['','全部在用'],['low','低库存'],['reserved','有预留'],['prizes','可作奖品'],['regular','仅日常使用'],['inactive','已停用']]
watch(filter,()=>{page.value=1;selection.value=[]})
watch(filtered,v=>{page.value=Math.min(page.value,Math.ceil(v.length/pageSize)||1)})
onMounted(()=>{
  if(route.query.new) openEditor()
  if(route.query.import) openImport()
  if(route.query.item) view(route.query.item)
  if(route.query.new || route.query.import || route.query.item) router.replace('/admin/inventory')
})
function openEditor(row) {
  if(!row)return movement.value.open('NEW')
  Object.assign(form,{ id:null, revision:null, name:'',sku:'',category:'',unit:'件',location:'',note:'',
    opening:0,threshold:0,for_prize:false,active:true },row || {},{requestId:crypto.randomUUID()})
  editMore.value=false
  editing.value=true
}
async function save(){
  if(busy.value) return
  if(!form.name.trim() || !form.unit.trim()) return ElMessage.warning('请填写物品名称和单位')
  if([form.opening,form.threshold].some(q=>!Number.isSafeInteger(q) || q<0 || q>100000000)) return ElMessage.warning('期初数量和预警值须为 0 到 100000000 之间的整数')
  try {
    busy.value=true
    const path='/inventory/items'
    await api.put(path+'/'+form.id,form)
    ElMessage.success('物品档案已更新')
    editing.value=false
    Object.assign(filter,{text:'',category:'',mode:form.active?'':'inactive'})
    await load()
  } catch(e) { report(e) } finally {busy.value=false}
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
  exportBook('物品建档模板',inventoryColumns,[['示例手提袋','WC-001','箱包','个','A 架',10,2,'是','导入前替换示例']]).catch(report)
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
        <el-input v-model="filter.text" :prefix-icon="Search" placeholder="搜索名称、编码、位置或备注" clearable/>
        <el-select v-model="filter.category" clearable placeholder="所有分类" aria-label="分类"><el-option v-for="cat in categories" :key="cat" :label="cat" :value="cat"/></el-select>
        <el-select v-model="filter.mode" aria-label="筛选物品" placeholder="全部在用"><el-option v-for="[v,label] in filters" :key="v" :label="label" :value="v"/></el-select>
        <span>共 {{ filtered.length }} 种</span>
      </div>
      <div v-if="filter.mode!=='inactive' && enabled.length" class="stock-selection">
        <el-checkbox :model-value="!!onPage.length&&checked===onPage.length" :indeterminate="checked>0&&checked<onPage.length" :disabled="!onPage.length" @change="togglePage">本页全选</el-checkbox>
        <span v-if="selected.length">已选 {{selected.length}} 种</span>
        <el-button v-if="selected.length" link type="primary" @click="selection=[]">清空选择</el-button>
        <div class="stock-batch-actions">
          <el-button :icon="BottomLeft" @click="movement.open('IN',selected)">批量入库</el-button>
          <el-button type="primary" plain :icon="TopRight" @click="movement.open('OUT',selected)">批量出库</el-button>
        </div>
      </div>
      <el-alert v-if="failed" type="error" :title="failed" :closable="false"/>
      <div v-else v-loading="loading" class="table-wrap stock-table">
        <table class="simple-table">
          <thead><tr><th>名称 / 编码</th><th>分类 / 位置</th><th>用途</th><th>实存</th><th>预留</th><th>可用</th><th>预警值</th><th>操作</th></tr></thead>
          <tbody>
            <tr v-for="i in rows" :key="i.id">
              <td><div class="stock-pick">
                <el-checkbox v-if="i.active" :model-value="selection.includes(i.id)" :aria-label="'选择'+i.name" @change="toggleOne(i.id,$event)"/>
                <button class="stock-photo" :aria-label="'图片与橱窗设置 '+i.name" title="图片与橱窗设置" @click="editListing(i)">
                  <img v-if="images[i.image_key]" :src="images[i.image_key]" alt=""><Picture v-else/>
                </button>
                <div><button class="name-link" @click="view(i.id)">{{i.name}}</button><small>{{i.sku}}</small></div>
              </div></td>
              <td>{{i.category||'未分类'}}<small>{{i.location||'未设位置'}}</small></td>
              <td><span class="chip" :class="i.active && i.for_prize?'plus':'neutral'">{{!i.active?'已停用':i.for_prize?'可作奖品':'日常使用'}}</span></td>
              <td>{{fmt(i.on_hand)}} {{i.unit}}</td><td>{{fmt(i.reserved)}}</td>
              <td><b :class="{minus:isLow(i)}">{{fmt(i.available)}}</b><small v-if="isLow(i)" class="minus">低库存</small></td>
              <td>{{fmt(i.threshold)}}</td>
              <td class="row-actions">
                <template v-if="i.active">
                  <button @click="movement.open('IN',i)">入库</button><button :disabled="i.available===0" @click="movement.open('OUT',i)">出库</button>
                  <button @click="movement.open('COUNT',i)">盘点</button>
                </template>
                <button @click="openEditor(i)">编辑</button><button @click="view(i.id)">详情</button>
              </td>
            </tr>
          </tbody>
        </table>
      </div>
      <div v-if="!filtered.length && !failed && !loading" class="no-results">
        <img class="mascot" src="/stickers/check.webp" width="100" height="100" alt="立小麒正在找物品"/>
        <p>{{all.length?'没有符合条件的物品':'暂无物品，先建档并填写实际库存'}}</p>
        <el-button v-if="!all.length" type="primary" @click="openEditor()">新增物品</el-button>
      </div>
      <el-pagination v-if="filtered.length>pageSize" v-model:current-page="page" :page-size="pageSize" :total="filtered.length" layout="prev,pager,next"/>
    </div>
    <StockMove ref="movement" :items="all" @saved="saved"/>
    <el-dialog v-model="editing" class="stock-editor" title="编辑物品" width="560px" :close-on-click-modal="false" :show-close="!busy" destroy-on-close>
      <el-form label-position="top" @submit.prevent>
        <div class="form-row edit-grid">
          <el-form-item label="物品名称" required><el-input v-model="form.name" aria-required="true" maxlength="100" placeholder="不同规格请在名称中区分"/></el-form-item>
          <el-form-item label="物品编码"><el-input v-model="form.sku" maxlength="40" :disabled="!!form.id" placeholder="留空自动生成"/></el-form-item>
          <el-form-item label="分类"><el-select v-model="form.category" placeholder="选择或输入新分类" filterable allow-create default-first-option clearable><el-option v-for="cat in categories" :key="cat" :label="cat" :value="cat"/></el-select></el-form-item>
          <el-form-item label="计量单位" required><el-input v-model="form.unit" aria-required="true" maxlength="12" placeholder="件、套、个…"/></el-form-item>
          <el-form-item label="低库存预警值" required><el-input-number v-model="form.threshold" aria-required="true" inputmode="numeric" controls-position="right"/></el-form-item>
          <el-form-item label="使用状态"><el-switch v-model="form.active" :disabled="form.on_hand>0" active-text="在用" inactive-text="停用"/></el-form-item>
          <el-form-item label="可作奖品"><el-switch v-model="form.for_prize" :disabled="!!form.id && form.reserved>(form.shop_reserved||0)" active-text="允许预留"/></el-form-item>
          <el-button class="edit-more" link type="primary" :aria-expanded="editMore" @click="editMore=!editMore">
            {{editMore?'收起':'更多'}}<el-icon><component :is="editMore?ArrowUp:ArrowDown"/></el-icon>
          </el-button>
        </div>
        <el-form-item v-if="editMore" label="库位"><el-input v-model="form.location" maxlength="100" placeholder="选填，库房、货架或柜号"/></el-form-item>
        <el-form-item label="备注"><el-input v-model="form.note" type="textarea" :rows="2" maxlength="500" show-word-limit/></el-form-item>
        <p class="hint">可用数量低于或等于预警值时提醒。停用前需清空实存，流水将保留。</p>
      </el-form>
      <template #footer><el-button :disabled="busy" @click="editing=false">取消</el-button><el-button type="primary" :loading="busy" @click="save">保存物品</el-button></template>
    </el-dialog>
    <el-dialog v-model="importing" title="批量建立物品档案" width="660px" :close-on-click-modal="false" :show-close="!busy">
      <p class="hint">仅新增物品，期初数量将记入流水。名称或编码重复时整批取消。一次最多 1000 行。</p>
      <div class="actions import-tools"><el-button @click="template">下载模板</el-button><el-button :loading="busy" @click="upload.click()">选择 Excel</el-button>
        <input ref="upload" type="file" hidden accept=".xlsx" @change="chooseFile"/></div>
      <template v-if="importRows.length">
        <p>共 {{importRows.length}} 种，期初数量合计 {{fmt(importRows.reduce((s,r)=>s+r.opening,0))}}，预览前 10 行</p>
        <div class="table-wrap"><table class="simple-table"><thead><tr><th>物品名称</th><th>编码</th><th>期初</th><th>可作奖品</th></tr></thead>
          <tbody><tr v-for="(r,index) in importRows.slice(0,10)" :key="index"><td>{{r.name}}</td><td>{{r.sku||'自动生成'}}</td><td>{{r.opening}} {{r.unit}}</td><td>{{r.for_prize?'是':'否'}}</td></tr></tbody></table></div>
      </template>
      <template #footer><el-button :disabled="busy" @click="importing=false">取消</el-button><el-button type="primary" :disabled="!importRows.length" :loading="busy" @click="submitImport">确认导入</el-button></template>
    </el-dialog>
    <el-drawer v-model="drawer" title="物品详情" size="min(480px, 100%)">
      <div v-if="detail" class="detail">
        <h2>{{detail.item.name}}</h2><p>{{detail.item.sku}} · {{detail.item.category||'未分类'}} · {{detail.item.location||'未设位置'}}</p>
        <p v-if="detail.item.note">{{detail.item.note}}</p>
        <div class="balance-bar"><span>实存 {{detail.item.on_hand}}</span><span>预留 {{detail.item.reserved}}</span><span>可用 {{detail.item.available}} {{detail.item.unit}}</span></div>
        <el-button type="primary" @click="router.push('/admin/ledger?item='+detail.item.id)">查看全部流水</el-button>
        <el-button @click="editListing(detail.item)">图片与橱窗设置</el-button>
        <h3>预留去向</h3>
        <div v-for="a in detail.holds" :key="a.id" class="detail-row"><span>{{a.name}} · {{stateName[a.status]}}</span><b>{{a.quantity}} {{detail.item.unit}}</b></div>
        <div v-for="r in detail.shopHolds" :key="'shop-'+r.id" class="detail-row">
          <span>申领 #{{r.id}} · {{r.department}} · {{r.applicant}}</span><b>{{r.quantity}} {{detail.item.unit}}</b>
        </div>
        <p v-if="!detail.holds.length&&!detail.shopHolds?.length">暂无预留</p>
        <h3>档案变更</h3>
        <details v-for="c in detail.changes" :key="c.id">
          <summary>{{when(c.created_at)}} · {{c.actor}} {{c.changes.before?'修改':'创建'}}</summary>
          <p v-if="(c.changes.before?.image_key||null)!==(c.changes.after.image_key||null)">{{c.changes.after.image_key?'更新货品图片':'移除货品图片'}}</p>
          <template v-for="[key,label] in Object.entries({name:'名称',category:'分类',unit:'单位',location:'位置',threshold:'预警值',for_prize:'可作奖品',note:'备注',active:'在用',shop_category:'橱窗分类',shop_enabled:'允许申领',shop_listed:'上架展示'})" :key="key">
            <p v-if="c.changes.before?.[key]!==c.changes.after[key]">{{label}}　{{c.changes.before?.[key]??'—'}} → {{c.changes.after[key]}}</p>
          </template>
        </details>
      </div>
      <div v-else v-loading="true" class="no-results"></div>
    </el-drawer>
  </section>
</template>

<style scoped>
.edit-more {justify-self:end;align-self:end;margin-bottom:22px}
.edit-more :deep(.el-icon) {margin-left:4px}
@media(max-width:620px), (max-height:800px){
  :global(.el-dialog.stock-editor) {display:flex;flex-direction:column;margin:10px auto;max-height:calc(100dvh - 20px)}
  :global(.stock-editor .el-dialog__body) {min-height:0;overflow-y:auto;overscroll-behavior:contain;scrollbar-width:thin;padding:2px}
}
@media(max-width:620px){
  .form-row.edit-grid {grid-template-columns:repeat(2,minmax(0,1fr));column-gap:12px}
  .edit-grid>.el-form-item:nth-child(-n+2) {grid-column:1/-1}
  .edit-grid>.el-form-item {margin-bottom:12px}
  .edit-more {margin-bottom:16px}
}
.stock-selection,.stock-batch-actions,.stock-pick {display:flex;align-items:center;gap:12px}
.stock-selection {flex-wrap:wrap;margin:0 0 13px;gap:7px 14px;font-size:14px;color:var(--muted)}
.stock-selection .el-checkbox,.stock-pick .el-checkbox {margin:0}
.stock-batch-actions {margin-left:auto;gap:9px}
.stock-photo {flex:none;display:grid;place-items:center;width:40px;height:40px;background:#f1f6ff;border-radius:7px;overflow:hidden;color:#84a0c3}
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
