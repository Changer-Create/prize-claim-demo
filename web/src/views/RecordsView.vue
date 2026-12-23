<script setup>
import { computed,inject,onMounted,reactive,ref } from 'vue'
import { useRouter } from 'vue-router'
import { api,report } from '../api/client.js'
import { exportBook,readBook,winnerColumns } from '../api/excel.js'
import { when } from '../domain.js'
const props=defineProps({mode:String})
const {selected,loadActivities}=inject('events')
const router=useRouter()
const event=selected.value
const base='/activities/'+event?.id
const rows=ref([]),stock=ref([]),loading=ref(false),busy=ref(false),dialog=ref(false),form=reactive({}),editing=ref()
const keyword=ref(''),status=ref(''),picker=ref(),page=ref(1),size=30
const title={winners:'中奖名单',stocks:'活动预留',claims:'领取记录'}[props.mode]
const choices=computed(()=>stock.value.filter(i=>i.active && i.for_prize))
const filtered=computed(()=>rows.value.filter(r=>{
  if(status.value && (props.mode==='claims'?r.claim_type:r.status)!==status.value) return false
  return [r.employee_name,r.employee_no,r.prize_name,r.department,r.actual_receiver,r.actual_receiver_no,r.sku]
    .some(v=>String(v||'').toLowerCase().includes(keyword.value.trim().toLowerCase()))
}))
const isEnded=computed(()=>event?.status==='ENDED')
const canEdit=computed(()=>event && !isEnded.value && !busy.value)
async function load(){
  if(!event) return
  loading.value=true
  try{
    const [main,inventory]=await Promise.all([api.get(base+'/'+(props.mode==='winners'?'records':props.mode)),
      props.mode==='winners'?api.get('/inventory/overview'):null])
    rows.value=main.data
    stock.value=inventory?.data.items || []
    page.value=1
  } catch(e){report(e)} finally{loading.value=false}
}
async function updated(){
  await Promise.all([load(),loadActivities(event.id)])
}
function open(row){
  editing.value=row?.id
  Object.assign(form,{employeeName:row?.employee_name||'',employeeNo:row?.employee_no||'',department:row?.department||'',
    prizeName:row?.prize_name||'',quantity:row?.quantity||1,revision:row?.claim_revision})
  dialog.value=true
}
async function save(){
  if(busy.value) return
  if(!form.employeeName.trim() || !form.employeeNo.trim() || !form.prizeName) return ElMessage.warning('请填写完整中奖信息')
  if(!Number.isSafeInteger(form.quantity) || form.quantity<1 || form.quantity>99999999) return ElMessage.warning('数量须为 1 到 99999999 之间的整数')
  busy.value=true
  try{
    if(editing.value) await api.put(base+'/records/'+editing.value,form)
    else await api.post(base+'/records',form)
    dialog.value=false
    ElMessage.success('已保存并更新活动预留')
    await updated()
  } catch(e){report(e)} finally{busy.value=false}
}
async function remove(row){
  try{
    await ElMessageBox.confirm('删除 '+row.employee_name+' 的“'+row.prize_name+'”记录并释放对应预留？','删除记录',{type:'warning'})
    await api.delete(base+'/records/'+row.id)
    ElMessage.success('已删除并释放预留')
    await updated()
  }catch(e){report(e)}
}
async function importList(e) {
  const file=e.target.files?.[0]
  if(!file) return
  e.target.value=''
  busy.value=true
  try{
    if(file.name.toLowerCase().endsWith('.xls')){
      await ElMessageBox.confirm('旧版表格将直接交由服务器校验，成功后预留库存。建议另存为 .xlsx 后预览。','导入旧版表格')
      const data=new FormData();data.append('file',file)
      await api.post(base+'/import',data)
    }else{
      const sheet=await readBook(file,['姓名','工号','奖品名称','数量'],10000)
      const data=sheet.map(x=>({employeeName:x['姓名'],employeeNo:x['工号'],department:x['部门']||'',prizeName:x['奖品名称'],quantity:x['数量']}))
      const count=new Map()
      const seen=new Set()
      data.forEach((row,n)=>{
        if(!row.employeeName || !row.employeeNo || !row.prizeName || !/^[1-9][0-9]{0,7}$/.test(row.quantity)) throw new Error('第 '+(n+2)+' 行缺少姓名、工号、奖品或正整数数量')
        const key=JSON.stringify([row.employeeNo,row.prizeName])
        if(seen.has(key)) throw new Error('第 '+(n+2)+' 行工号和奖品重复')
        seen.add(key)
        count.set(row.prizeName,(count.get(row.prizeName)||0)+Number(row.quantity))
      })
      const summary=[...count].map(([name,q])=>{
        const item=choices.value.find(i=>i.name===name)
        if(!item) throw new Error('“'+name+'”未建档或未开启可作奖品')
        if(q>item.available) throw new Error('“'+name+'”需要 '+q+'，当前仅可用 '+item.available)
        return name+' × '+q
      })
      await ElMessageBox.confirm('即将导入 '+data.length+' 条中奖记录并预留 '+count.size+' 种物品。'+summary.slice(0,10).join('、')+(summary.length>10?' 等。':'。'),'核对预留',{confirmButtonText:'确认导入'})
      await api.post(base+'/import',{rows:data})
    }
    ElMessage.success('已导入并预留')
    await updated()
  } catch(e){report(e)} finally{busy.value=false}
}
function template(){
  exportBook('中奖名单模板',winnerColumns,[['示例员工','001001','示例部门',choices.value[0]?.name||'请填写物品名称',1]]).catch(report)
}
function exportList(){
  const header=props.mode==='claims'?
    ['活动','姓名','工号','部门','奖品名称','数量','领取方式','实际领取人','实际领取工号','模式','批次','领取时间','核销人员','备注']:
    [...winnerColumns,'领取状态','领取时间']
  const data=filtered.value.map(r=>{
    const common=[r.employee_name,r.employee_no,r.department,r.prize_name,r.quantity]
    return props.mode==='claims'?[event.name,...common,r.claim_type==='PROXY'?'代领':'本人',r.actual_receiver,r.actual_receiver_no,
      r.claim_mode==='SELF_CLAIM'?'员工自领取':'工作人员核销',r.claim_batch_id||'',when(r.claimed_time),r.staff_name,r.remark]:
      [...common,r.status==='CLAIMED'?'已领取':'待领取',when(r.claimed_time)]
  })
  exportBook(title+'-'+event.name,header,data).catch(report)
}
onMounted(load)
</script>
<template>
  <section>
    <div class="page-heading">
      <h1>{{title}}</h1>
      <div v-if="event" class="actions">
        <template v-if="mode==='winners'">
          <el-button @click="template">下载模板</el-button>
          <el-button :disabled="!canEdit" :loading="busy" @click="picker.click()">导入 Excel</el-button>
          <input hidden ref="picker" type="file" accept=".xlsx,.xls" @change="importList"/>
        </template>
        <el-button v-if="mode!=='stocks'" :disabled="!filtered.length" @click="exportList">导出 Excel</el-button>
        <el-button v-if="mode==='winners'" :disabled="!canEdit" type="primary" @click="open()">新增中奖记录</el-button>
        <el-button v-if="mode==='stocks'" type="primary" @click="router.push('/admin/inventory')">查看物品库存</el-button>
      </div>
    </div>
    <div v-if="!event" class="panel no-results"><p>请先创建并选择活动</p><router-link to="/admin/activities">前往活动管理</router-link></div>
    <div v-else class="panel content-panel">
      <div class="filters">
        <el-input clearable v-model="keyword" :placeholder="mode==='stocks'?'搜索物品名称或编码':'搜索姓名、工号或奖品'" @input="page=1"/>
        <el-select v-if="mode!=='stocks'" v-model="status" clearable placeholder="全部" @change="page=1">
          <template v-if="mode==='claims'"><el-option label="本人领取" value="SELF"/><el-option label="代领" value="PROXY"/></template>
          <template v-else><el-option label="待领取" value="WAITING"/><el-option label="已领取" value="CLAIMED"/></template>
        </el-select>
        <span>共 {{filtered.length}} 条</span>
      </div>
      <el-alert v-if="isEnded" :closable="false" type="info" title="活动已结束，未领取物品已释放预留。"/>
      <p v-else-if="mode==='winners'" class="hint">添加名单即预留，核销后扣减实存。修改记录后，请重新生成对应领取码。</p>
      <div v-loading="loading" class="table-wrap">
        <table v-if="mode==='stocks'" class="simple-table mobile-rows reserve-list">
          <thead><tr><th>奖品名称</th><th>名单数量</th><th>已领取</th><th>本场预留</th><th>全部实存</th><th>目前可用</th></tr></thead>
          <tbody><tr v-for="r in filtered.slice((page-1)*size,page*size)" :key="r.id">
            <td><b>{{r.prize_name}}</b><small>{{r.sku}}</small></td><td data-label="名单数量">{{r.total_quantity}} {{r.unit}}</td>
            <td data-label="已领取">{{r.claimed_quantity}}</td><td data-label="本场预留">{{r.reserved_here}}</td><td data-label="全部实存">{{r.on_hand}}</td><td data-label="可用">{{r.available}}</td>
          </tr></tbody>
        </table>
        <table v-else :class="['simple-table','mobile-rows',mode+'-list']">
          <thead><tr><th>姓名 / 工号</th><th>部门</th><th>奖品</th><th>数量</th>
            <template v-if="mode==='winners'"><th>状态</th><th>操作</th></template>
            <template v-else><th>领取人 / 工号</th><th>方式</th><th>领取时间 / 批次</th><th>核销人员</th><th>备注</th></template>
          </tr></thead>
          <tbody><tr v-for="r in filtered.slice((page-1)*size,page*size)" :key="r.id">
            <td><b>{{r.employee_name}}</b><small>{{r.employee_no}}</small></td><td>{{r.department||'—'}}</td><td data-label="奖品">{{r.prize_name}}</td><td data-label="数量">{{r.quantity}}</td>
            <template v-if="mode==='winners'">
              <td><span class="chip" :class="r.status==='CLAIMED'?'plus':'hold'">{{r.status==='CLAIMED'?'已领取':'待领取'}}</span></td>
              <td class="row-actions"><template v-if="r.status==='WAITING' && canEdit"><button @click="open(r)">编辑</button><button class="danger" @click="remove(r)">删除</button></template><span v-else>—</span></td>
            </template>
            <template v-else><td data-label="领取人">{{r.actual_receiver}}<small>{{r.actual_receiver_no}}</small></td>
              <td data-label="领取方式">{{r.claim_type==='PROXY'?'代领':'本人领取'}}<small>{{r.claim_mode==='SELF_CLAIM'?'员工自领取':'工作人员核销'}}</small></td>
              <td data-label="领取时间">{{when(r.claimed_time)}}<small v-if="r.claim_batch_id">#{{r.claim_batch_id}}</small></td><td data-label="核销人员">{{r.staff_name}}</td><td data-label="备注" class="wrap-note">{{r.remark||'—'}}</td>
            </template>
          </tr></tbody>
        </table>
      </div>
      <p v-if="!filtered.length && !loading" class="no-results">本活动暂无符合条件的记录</p>
      <el-pagination v-if="filtered.length>size" v-model:current-page="page" :total="filtered.length" :page-size="size" layout="prev,pager,next"/>
    </div>
    <el-dialog v-model="dialog" width="520px" :title="editing?'编辑中奖记录':'新增中奖记录'" :close-on-click-modal="false">
      <el-form label-position="top">
        <div class="form-row">
          <el-form-item label="员工姓名" required><el-input v-model="form.employeeName" maxlength="100"/></el-form-item>
          <el-form-item label="员工工号" required><el-input v-model="form.employeeNo" maxlength="80"/></el-form-item>
        </div>
        <el-form-item label="部门"><el-input v-model="form.department" maxlength="120"/></el-form-item>
        <el-form-item label="奖品" required><el-select v-model="form.prizeName" filterable placeholder="选择已建档的奖品">
          <el-option v-for="i in choices" :key="i.id" :label="i.name+' · 可用 '+i.available+' '+i.unit" :value="i.name"/>
        </el-select></el-form-item>
        <p v-if="!choices.length" class="hint">请先在物品库存中增加物品并开启“可作奖品”。</p>
        <el-form-item label="数量" required><el-input-number v-model="form.quantity" inputmode="numeric"/></el-form-item>
      </el-form>
      <template #footer><el-button @click="dialog=false">取消</el-button><el-button type="primary" :loading="busy" @click="save">保存并预留</el-button></template>
    </el-dialog>
  </section>
</template>
