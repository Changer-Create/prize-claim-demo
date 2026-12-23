<script setup>
import { computed, reactive, ref } from 'vue'
import { api, errorMessage, report } from '../api/client.js'
import { exportBook, readBook } from '../api/excel.js'
import { departmentColumns,departmentLabel,departmentSheet,planDepartments,unassigned } from '../department.js'

const props=defineProps({base:{type:String,required:true},rows:{type:Array,required:true}})
const emit=defineEmits(['saved'])
const visible=ref(false),busy=ref(false),picker=ref(),plan=ref(),failure=ref(''),single=ref(false)
const form=reactive({name:'',no:'',department:''})
const options=computed(()=>[...new Set(props.rows.map(r=>r.department).filter(v=>!unassigned(v)))].sort((a,b)=>a.localeCompare(b,'zh-CN')))
function suggest(value,done){done(options.value.filter(s=>s.toLowerCase().includes(value.trim().toLowerCase())).slice(0,35).map(value=>({value})))}
function open(row){
  single.value=!!row
  plan.value=null
  failure.value=''
  Object.assign(form,{name:row?.employee_name||'',no:row?.employee_no||'',department:row?.department||''})
  visible.value=true
}
function download(){exportBook('部门回填表',departmentColumns,departmentSheet(props.rows)).catch(report)}
async function read(e){
  const file=e.target.files?.[0]
  if(!file) return
  e.target.value=''
  busy.value=true
  plan.value=null
  failure.value=''
  try {
    const sheet=await readBook(file,departmentColumns,10000)
    preview(sheet)
  } catch(e){failure.value=errorMessage(e)} finally{busy.value=false}
}
function preview(sheet){
  failure.value=''
  try{
    const prepared=planDepartments(sheet,props.rows)
    if(!prepared.rows.length) throw new Error('表中没有需要更新的部门。空白部门会跳过，已领取记录保留原样。')
    plan.value=prepared
  } catch(e){failure.value=errorMessage(e)}
}
function prepareOne(){preview([{'姓名':form.name,'工号':form.no,[departmentLabel]:form.department}])}
async function save(){
  if(!plan.value || busy.value) return
  busy.value=true
  try{
    const {data}=await api.post(props.base+'/departments',{rows:plan.value.rows})
    ElMessage.success('已更新 '+data.people+' 人、'+(data.records+data.pending)+' 条部门信息')
    visible.value=false
    emit('saved')
  }catch(e){failure.value=errorMessage(e);plan.value=null}
  finally{busy.value=false}
}
defineExpose({open})
</script>
<template>
  <el-dialog v-model="visible" :title="single?'修改部门（旗下公司）':'批量更新部门（旗下公司）'" width="630px"
    :close-on-click-modal="false" :close-on-press-escape="!busy" :show-close="!busy" destroy-on-close>
    <p class="dept-guide">集团本部请填写一级部门，其他组织请填写旗下公司名称。</p>
    <div v-if="single && !plan">
      <p>{{form.name}} · {{form.no}}</p>
      <el-autocomplete v-model="form.department" :fetch-suggestions="suggest" placeholder="填写部门或旗下公司" maxlength="120" clearable
        aria-label="部门（旗下公司）" style="width:100%" @keyup.enter="prepareOne"/>
    </div>
    <template v-if="!single && !plan">
      <p class="dept-guide">按姓名和工号匹配本场所有待领取、待分配记录。空白部门会跳过。工号列请用文本格式，保留前导零。</p>
      <div class="dept-actions">
        <el-button :disabled="busy" @click="download">下载本场回填表</el-button>
        <el-button :loading="busy" @click="picker.click()" type="primary">选择 Excel</el-button>
        <input ref="picker" hidden type="file" accept=".xlsx" @change="read"/>
      </div>
    </template>
    <template v-if="plan">
      <p class="dept-guide"><strong>将更新 {{plan.rows.length}} 人 · {{plan.changed}} 条记录</strong>
        <span v-if="plan.skipped">，跳过 {{plan.skipped}} 行空白部门</span>
      </p>
      <div class="dept-preview">
        <div v-for="r in plan.preview" :key="r.employeeNo">
          <span><b>{{r.employeeName}}</b> · {{r.employeeNo}}</span>
          <span>{{r.before}} → <b>{{r.department}}</b>（{{r.count}} 条）</span>
        </div>
      </div>
      <p class="dept-guide">只更新部门，不改变奖品和库存。涉及变更的旧领取码将失效，请重新生成。</p>
    </template>
    <p v-if="failure" role="alert" class="dept-failure">{{failure}}</p>
    <template #footer>
      <el-button :disabled="busy" @click="plan ? (plan=null) : (visible=false)">{{plan?'返回修改':'取消'}}</el-button>
      <el-button v-if="plan" type="primary" :loading="busy" @click="save">确认更新</el-button>
      <el-button v-else-if="single" type="primary" :disabled="!form.department.trim()" @click="prepareOne">预览修改</el-button>
    </template>
  </el-dialog>
</template>
<style scoped>
.dept-guide,.dept-failure {margin:0 0 14px;font-size:14px;line-height:1.7}
.dept-failure {color:var(--error);margin-top:12px}
.dept-actions {display:flex;flex-wrap:wrap;gap:10px}
.dept-actions .el-button {margin:0}
.dept-preview {max-height:min(44vh,380px);overflow:auto;background:#f4f8ff;padding:8px 16px;border-radius:12px;margin-bottom:14px}
.dept-preview div {display:flex;justify-content:space-between;gap:6px 16px;flex-wrap:wrap;padding:11px 0;overflow-wrap:anywhere}
.dept-preview div+div {border-top:1px solid var(--line)}
.dept-preview span:last-child b {color:var(--primary)}
</style>
