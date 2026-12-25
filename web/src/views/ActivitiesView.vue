<script setup>
import { inject,reactive,ref } from 'vue'
import { api,downloadApi,report } from '../api/client.js'
import { stateName } from '../domain.js'
import PosterShare from '../components/PosterShare.vue'
import { Plus } from '@element-plus/icons-vue'
const {activities,activityBusy,loadActivities,goEvent}=inject('events')
const dialog=ref(false),form=reactive({}),editing=ref(),busy=ref(false)
const qrDialog=ref(false),qr=ref(),picker=ref()
let qrRequest=0
function open(row) {
  editing.value=row?.id
  Object.assign(form,{
    name:row?.name||'',description:row?.description||'',start_time:row?.start_time||'',end_time:row?.end_time||'',
    status:row?.status||'NOT_STARTED',claim_mode:row?.claim_mode||'STAFF_VERIFY',allow_relaxed_proxy:Boolean(row?.allow_relaxed_proxy),
    allow_department_proxy:row?.allow_department_proxy ?? true
  })
  dialog.value=true
}
async function save(){
  if(busy.value || !form.name.trim()) return ElMessage.warning('请填写活动名称')
  if(form.start_time && form.end_time && form.start_time>form.end_time) return ElMessage.warning('请核对活动起止时间')
  busy.value=true
  try{
    if(form.status==='ENDED' && editing.value && activities.value.find(a=>a.id===editing.value)?.status!=='ENDED') {
      await ElMessageBox.confirm('活动结束后停止扫码和员工签收，未领取的预留数量会恢复可用。管理员补录时会重新检查库存。重新开启时将再次检查库存。','确认结束活动',{type:'warning'})
    }
    const pending=activities.value.find(a=>a.id===editing.value)?.pending_quantity
    if(form.status==='ACTIVE' && pending && activities.value.find(a=>a.id===editing.value)?.status!=='ACTIVE'){
      await ElMessageBox.confirm('还有 '+pending+' 份奖品待分配。开始后员工只能查询和领取已预留的奖品。','仍有待分配奖品',{confirmButtonText:'继续开启',cancelButtonText:'暂不开启',type:'warning'})
    }
    const {data}=editing.value?await api.put('/activities/'+editing.value,form):await api.post('/activities',form)
    dialog.value=false
    ElMessage.success('活动已保存')
    await loadActivities(data.id)
  } catch(e){report(e)} finally{busy.value=false}
}
async function remove(row){
  try{
    await ElMessageBox.confirm('将删除“'+row.name+'”及其中奖名单，包括待分配记录，并释放预留数量。','删除活动',{confirmButtonText:'删除',type:'warning'})
    await api.delete('/activities/'+row.id)
    ElMessage.success('已删除并释放预留')
    await loadActivities()
  } catch(e){report(e)}
}
async function showQr(row) {
  const current=++qrRequest
  qrDialog.value=true
  qr.value=null
  try{
    const {data}=await api.get(row?'/activities/'+row.id+'/qrcode':'/global-claim/qrcode')
    if(current===qrRequest) qr.value={data,activity:row}
  } catch(e){if(current===qrRequest){qrDialog.value=false;report(e)}}
}
async function importPack(event) {
  const file=event.target.files?.[0]
  if(!file) return
  event.target.value=''
  busy.value=true
  try{
    if(file.size>5242880) throw new Error('活动包不能超过 5 MB')
    let pack
    try{pack=JSON.parse(await file.text())}catch{throw new Error('无法读取活动包，请使用原系统导出的 .giftpkg 文件')}
    if(!pack?.activity?.name || !Array.isArray(pack?.records)) throw new Error('活动包格式不正确')
    const waiting=pack.records.filter(r=>r.status!=='CLAIMED')
    await ElMessageBox.confirm('活动“'+pack.activity.name+'”共 '+pack.records.length+' 条正式记录，待领 '+waiting.length+' 条。'+(pack.pending?.length?'另有 '+pack.pending.length+' 条待分配，不占用库存。':'')+'请先核对实物库存。导入后，未结束活动将预留待领数量，领取码需重新生成。','导入活动包',{confirmButtonText:'确认导入',type:'warning'})
    const {data}=await api.post('/activities/package-import',{package:pack})
    ElMessage.success('活动已导入')
    await loadActivities(data.id)
  }catch(e){report(e)}finally{busy.value=false}
}
</script>
<template>
  <section>
    <div class="page-heading"><h1>活动管理</h1>
      <div class="actions">
        <el-button @click="showQr()">跨活动领奖码</el-button>
        <el-button :loading="busy" @click="picker.click()">导入活动</el-button><input ref="picker" type="file" hidden accept=".giftpkg" @change="importPack"/>
        <el-button type="primary" :icon="Plus" @click="open()">创建活动</el-button>
      </div>
    </div>
    <div class="panel content-panel" v-loading="activityBusy">
      <div class="table-wrap">
        <table class="simple-table mobile-rows activity-list">
          <thead><tr><th>活动名称</th><th>状态</th><th>中奖人数</th><th>已领完</th><th>还有奖品未领</th><th>领奖模式</th><th>操作</th></tr></thead>
          <tbody>
            <tr v-for="a in activities" :key="a.id">
              <td><button class="name-link" @click="goEvent(a.id)">{{a.name}}</button><small>{{a.start_time||'未设置开始时间'}}</small></td>
              <td><span class="chip" :class="a.status==='ACTIVE'?'plus':'neutral'">{{stateName[a.status]}}</span></td>
              <td data-label="中奖人数">{{a.winner_count}} 人<small v-if="a.pending_quantity" class="pending-text">待分配 {{a.pending_quantity}} 份</small></td><td data-label="已领完">{{a.completed_people}} 人</td>
              <td data-label="还有奖品未领">
                <button class="due-link" @click="goEvent(a.id,'claims?view=waiting')">{{a.waiting_people}} 人 · {{a.waiting_quantity}} 件</button>
                <small v-if="a.partial_people">含部分已领 {{a.partial_people}} 人</small>
              </td>
              <td data-label="领奖模式">{{a.claim_mode==='STAFF_VERIFY'?'工作人员核销':'员工自领取'}}<small v-if="a.allow_department_proxy && a.claim_mode==='STAFF_VERIFY'">同部门一键代领</small><small v-if="a.allow_relaxed_proxy">允许宽松代领</small></td>
              <td class="row-actions"><button @click="goEvent(a.id)">名单</button><button @click="goEvent(a.id,'stocks')">预留</button><button @click="showQr(a)">活动二维码</button>
                <button @click="downloadApi('/activities/'+a.id+'/package',a.name+'.giftpkg')">导出</button><button @click="open(a)">编辑</button>
                <button class="danger" :disabled="a.claimed_count>0" :title="a.claimed_count?'已有领取记录，请改为已结束':''" @click="remove(a)">删除</button></td>
            </tr>
          </tbody>
        </table>
      </div>
      <div v-if="!activities.length && !activityBusy" class="no-results"><p>暂无活动。请先在物品库存中建档，再创建活动并添加名单。</p><router-link to="/admin/inventory">前往物品库存</router-link></div>
      <p class="hint">未开始和进行中的活动按正式名单预留库存，待分配的奖品暂不占用库存。活动结束后自动释放未领部分，已有领取记录的活动不能删除。</p>
    </div>
    <el-dialog v-model="dialog" :title="editing?'编辑活动':'创建活动'" width="565px" :close-on-click-modal="false">
      <el-form label-position="top">
        <el-form-item label="活动名称" required><el-input v-model="form.name" maxlength="200"/></el-form-item>
        <el-form-item label="活动描述"><el-input v-model="form.description" type="textarea" maxlength="2000" :rows="2"/></el-form-item>
        <div class="form-row"><el-form-item label="开始时间"><el-date-picker type="datetime" v-model="form.start_time" value-format="YYYY-MM-DD HH:mm:ss"/></el-form-item>
          <el-form-item label="结束时间"><el-date-picker type="datetime" v-model="form.end_time" value-format="YYYY-MM-DD HH:mm:ss"/></el-form-item></div>
        <el-form-item label="活动状态"><el-radio-group v-model="form.status"><el-radio-button v-for="(value,key) in stateName" :key="key" :value="key">{{value}}</el-radio-button></el-radio-group></el-form-item>
        <p class="hint">时间供活动说明使用，实际开放和结束由上方状态控制。</p>
        <el-form-item label="领奖模式"><el-radio-group v-model="form.claim_mode"><el-radio value="STAFF_VERIFY">工作人员核销</el-radio><el-radio value="SELF_CLAIM">员工自领取</el-radio></el-radio-group></el-form-item>
        <el-form-item v-if="form.claim_mode==='STAFF_VERIFY'" class="department-control">
          <el-switch v-model="form.allow_department_proxy" active-text="同部门一键代领"/>
          <p class="hint">核对本场名单中的姓名和工号后，只能勾选同部门的待领奖品，由工作人员统一核销。</p>
        </el-form-item>
        <el-form-item><el-switch v-model="form.allow_relaxed_proxy" active-text="允许宽松代领"/></el-form-item>
        <el-alert v-if="form.allow_relaxed_proxy" type="warning" :closable="false" title="宽松代领允许按姓名和工号跨部门代领。仅需同部门一键代领时请关闭此项。"/>
      </el-form>
      <template #footer><el-button @click="dialog=false">取消</el-button><el-button type="primary" :loading="busy" @click="save">保存</el-button></template>
    </el-dialog>
    <el-dialog v-model="qrDialog" title="分享领奖二维码" width="836px" top="5vh" destroy-on-close>
      <div v-loading="!qr" style="min-height:220px">
        <PosterShare v-if="qr" :qr="qr.data" :activity="qr.activity"/>
      </div>
    </el-dialog>
  </section>
</template>
<style scoped>
.due-link {color:var(--primary);font-weight:600;padding:5px 0}
.due-link:hover {text-decoration:underline}
@media(max-width:760px){.activity-list td:nth-child(5){grid-column:span 2}}
</style>
