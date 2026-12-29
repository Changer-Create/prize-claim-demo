<script setup>
import {computed,reactive,ref,onMounted} from 'vue'
import {api,report,user} from '../api/client.js'
import {when} from '../domain.js'

const base='https://bjjralybdcuczwllxbvo.supabase.co/functions/v1/inventory-agent'
const config=JSON.stringify({mcpServers:{inventory:{type:'http',url:base+'/mcp',headers:{Authorization:'Bearer <智能体密钥>'}}}},null,2)
const labels={owner_disabled:'账号停用',owner_role:'角色变更',owner_deleted:'账号删除',stock:'库存查询',ledger:'流水查询',in:'入库',out:'出库',create:'创建',edit:'修改权限',rotate:'重置密钥',revoke:'停用'}
const agents=ref([]),items=ref([]),logs=ref([]),filter=ref(),tab=ref('智能体'),loading=ref(false),busy=ref(false)
const supervisor=user().role==='SUPER_ADMIN'
const ownerFilter=ref('all')
const ownerOptions=computed(()=>[...new Set(agents.value.filter(a=>!a.mine).map(a=>a.owner_name))])
const visible=computed(()=>agents.value.filter(a=>ownerFilter.value==='all'||(ownerFilter.value==='mine'?a.mine:a.owner_name===ownerFilter.value)))
const editor=ref(false),form=reactive({}),secret=ref(''),shown=ref(false)
const canWrite=computed(()=>form.grants?.some(v=>['in','out'].includes(v)))
const manage=async(action,data={})=>(await api.post('/inventory/agents',{...data,action})).data
let serial=0
async function load(more=false){
  const seq=++serial
  loading.value=true
  try{
    const data=await manage('list')
    if(seq!==serial)return
    agents.value=data.agents
    if(tab.value==='操作日志'){
      const data=await manage('logs',{id:filter.value||undefined,before:more?logs.value.at(-1)?.id:undefined})
      if(seq===serial)logs.value=more?[...logs.value,...data.logs]:data.logs
      if(more&&!data.logs.length)ElMessage.info('已到最后一页')
    }
  }catch(e){report(e)}finally{if(seq===serial)loading.value=false}
}
onMounted(load)
function view(name){tab.value=name;logs.value=[];if(name!=='接入指南')load()}
async function open(row,rotate=false){
  Object.assign(form,{owner:row?.owner_name,other:row?.mine===false,id:row?.id,revision:row?.revision,name:row?.name||'',grants:row?[...row.grants]:['stock'],
    scope:row?.item_ids.length?'selected':'shared',itemIds:[...(row?.item_ids||[])],maxQty:row?.max_qty||10,days:30,rotate})
  editor.value=true
  if(rotate)return
  items.value=[]
  try{items.value=(await api.get('/inventory/overview')).data.items}catch(e){report(e)}
}
async function save(){
  if(busy.value)return
  if(!form.rotate&&(!form.name.trim()||!form.maxQty||(form.scope==='selected'&&!form.itemIds.length)))return ElMessage.warning('请填写名称、单笔上限和授权范围')
  busy.value=true
  try{
    const {rotate,other,owner,...fields}=form
    const result=await manage(rotate?'rotate':form.id?'edit':'create',fields)
    editor.value=false
    if(result.key){secret.value=result.key;shown.value=true;ownerFilter.value='all';tab.value='智能体'}
    else ElMessage.success('权限已保存')
    await load()
  }catch(e){report(e)}finally{busy.value=false}
}
async function revoke(row){
  try{
    await ElMessageBox.confirm('停用后「'+row.owner_name+' / '+row.name+' #'+row.id+'」的密钥立即失效，历史流水和日志仍会保留。','停用智能体？',{confirmButtonText:'停用',cancelButtonText:'取消',type:'warning'})
    await manage('revoke',{id:row.id,revision:row.revision})
    await load()
  }catch(e){report(e)}
}
async function copy(value){
  try{await navigator.clipboard.writeText(value);ElMessage.success('已复制')}catch{ElMessage.warning('请手动选择并复制')}
}
function describe(d){
  if(d.owner)return [d.operator&&'操作人 '+d.operator,'原账号 '+d.owner,'密钥已失效'].filter(Boolean).join(' · ')
  if(d.admin)return [(d.operator||'管理员')+' #'+d.admin,d.name,d.grants.map(k=>labels[k]).join('、'),d.itemIds.length?'商品 #'+d.itemIds.join('、'):'全部共享库存','上限 '+d.maxQty,'有效至 '+when(d.expiresAt)].join(' · ')
  return [d.operator&&'操作人 '+d.operator,d.itemId&&'商品 #'+d.itemId,d.quantity&&d.quantity+' 件',d.movementId&&'流水 #'+d.movementId,d.replayed&&'重复请求，未重复记账',d.requestId,d.count!=null&&'返回 '+d.count+' 条'].filter(Boolean).join(' · ')||'—'
}
</script>
<template>
  <div class="agents">
    <div class="page-heading">
      <div><h1>开放平台</h1><p>每个账号可绑定多个智能体。{{supervisor?'你可以监管全部账号的智能体，创建的新密钥归自己所有。':'你的智能体只能访问本账号有权使用的共享库存。'}}</p></div>
      <el-button type="primary" @click="open()">创建智能体</el-button>
    </div>
    <div class="panel content-panel">
      <nav><button v-for="t in ['智能体','操作日志','接入指南']" :key="t" :aria-pressed="tab===t" @click="view(t)">{{t}}</button></nav>
      <section v-if="tab==='智能体'" v-loading="loading">
        <el-select v-if="supervisor" v-model="ownerFilter" aria-label="按所属账号筛选" filterable style="max-width:300px">
          <el-option label="全部账号" value="all"/><el-option label="我的智能体" value="mine"/>
          <el-option v-for="name in ownerOptions" :key="name" :label="name" :value="name"/>
        </el-select>
        <p v-if="!loading&&!visible.length&&agents.length" class="empty">当前账号下没有智能体</p>
        <p v-if="!loading&&!agents.length" class="empty">还没有智能体。创建后即可使用 API 或 MCP 接入，默认只开放共享库存查询。</p>
        <article v-for="a in visible" :key="a.id">
          <div><h3>{{a.name}} <small>#{{a.id}} · 尾号 {{a.suffix}}</small></h3>
            <p>所属账号　{{a.owner_name}} {{a.mine?'（本人）':!a.owner_id?'（已删除）':''}}</p>
            <p>{{a.grants.map(k=>labels[k]).join(' · ')}}　{{a.item_ids.length?'指定 '+a.item_ids.length+' 个规格':'全部共享库存'}} · 单笔上限 {{a.max_qty}}</p>
            <p>{{a.revoked_at?'已停用':Date.parse(a.expires_at)<=Date.now()?'已过期':'有效至 '+when(a.expires_at)}}</p>
          </div>
          <div class="row-actions">
            <button @click="filter=a.id;view('操作日志')">日志</button>
            <template v-if="!a.revoked_at">
              <button @click="open(a)">编辑权限</button><button v-if="a.mine" @click="open(a,true)">重置密钥</button>
              <button class="danger" @click="revoke(a)">停用</button>
            </template>
          </div>
        </article>
      </section>
      <section v-else-if="tab==='操作日志'" v-loading="loading">
        <el-select v-model="filter" clearable placeholder="全部智能体" @change="load()" style="max-width:280px">
          <el-option v-for="a in agents" :key="a.id" :label="a.owner_name+' / '+a.name+' #'+a.id" :value="a.id"/>
        </el-select>
        <el-button @click="load()">刷新</el-button>
        <article v-for="l in logs" :key="l.id"><div><strong>{{l.detail.agent||l.detail.name||l.name}} #{{l.agent_id}} · {{labels[l.operation]}} · {{l.status===200?'成功':'失败 '+l.status}}</strong>
          <p>{{l.owner_name}} · {{when(l.created_at)}} · {{describe(l.detail)}}</p></div></article>
        <p v-if="!logs.length&&!loading" class="empty">暂无操作记录</p>
        <el-button v-if="logs.length&&logs.length%50===0" @click="load(true)">加载更早记录</el-button>
      </section>
      <section v-else class="guide">
        <h3>用自己的管理员账号接入</h3>
        <p>每个客户端单独创建智能体，复制一次性密钥并保存到自己的凭据管理器。权限受所属管理员账号和密钥授权共同限制。账号被停用、删除或降为工作人员时，原密钥永久失效。恢复管理员权限后请重新创建。</p>
        <h3>MCP 接入</h3>
        <p>选择 Streamable HTTP，地址为 {{base}}/mcp。将密钥保存在客户端的凭据管理器中，用 Authorization 请求头发送。以下为通用配置示例。</p>
        <pre>{{config}}</pre><el-button @click="copy(config)">复制配置模板</el-button>
        <p>工具包括 inventory_stock、inventory_ledger、inventory_in 和 inventory_out，仅返回已授权工具。建议先测试只读查询。</p>
        <h3>HTTP API</h3>
        <p>所有接口使用 POST 和 JSON。将密钥保存到环境变量 LI_INVENTORY_KEY，运行以下只读示例。</p>
        <pre>curl '{{base}}/v1/stock' -H "Authorization: Bearer $LI_INVENTORY_KEY" -H 'Content-Type: application/json' -d '{"limit":10}'</pre>
        <p>/v1/capabilities 返回权限和单笔上限。/v1/stock 查库存，/v1/ledger 查流水。支持 keyword、itemId、limit（1 至 100），把 nextBefore 作为下一页的 before。</p>
        <p>/v1/in 入库支持 PURCHASE、RETURN、OTHER_IN。/v1/out 出库支持 USE、GIFT、SALE、DAMAGE、OTHER_OUT。</p>
        <pre>{"requestId":"每笔业务使用唯一 UUID","itemId":123,"revision":3,"quantity":1,"kind":"USE","party":"领取人","note":"用途"}</pre>
        <p>写入会即时变更真实库存。先从库存查询获取 id 和 revision，确认规格、数量和去向。超时原样重试，不能换单号。重复请求返回 replayed=true。遇到 409 请核对流水和库存。</p>
      </section>
    </div>
    <el-dialog v-model="editor" width="520px" :title="form.rotate?'重置密钥':form.id?'编辑权限':'创建智能体'" :close-on-click-modal="false" :show-close="!busy" :close-on-press-escape="!busy">
      <el-form label-position="top" @submit.prevent>
        <p v-if="form.other">正在管理 {{form.owner}} 的智能体。可授权范围限于该账号可用的共享库存。</p>
        <p v-if="form.rotate">将为「{{form.name}}」生成新密钥。原密钥立即失效，权限和历史记录保留。</p>
        <template v-else>
          <el-form-item label="智能体名称"><el-input v-model="form.name" maxlength="40" placeholder="例如 部门物资助手"/></el-form-item>
          <el-form-item label="操作权限"><el-checkbox-group v-model="form.grants">
            <el-checkbox v-for="k in ['stock','ledger','in','out']" :key="k" :value="k" :disabled="k==='stock'">{{labels[k]}}</el-checkbox>
          </el-checkbox-group></el-form-item>
          <el-form-item label="库存范围"><el-radio-group v-model="form.scope">
            <el-radio value="shared">全部共享库存</el-radio><el-radio value="selected">指定商品规格</el-radio>
          </el-radio-group></el-form-item>
          <el-form-item v-if="form.scope==='selected'"><el-select v-model="form.itemIds" filterable multiple placeholder="搜索商品名或尺码">
            <el-option v-for="i in items.filter(i=>!i.private_owner_id||(supervisor&&!form.other))" :key="i.id" :value="i.id" :label="(i.private_owner_id?'[私人] ':'')+i.name+' #'+i.id"/>
          </el-select></el-form-item>
          <el-form-item v-if="canWrite" label="单笔数量上限"><el-input-number v-model="form.maxQty" :min="1" :max="100000" step-strictly/></el-form-item>
          <p v-if="canWrite||form.grants?.includes('ledger')">流水可包含领取人和备注。授权入库或出库后，智能体可直接记账，无需逐笔审批。</p>
        </template>
        <el-form-item v-if="!form.id||form.rotate" label="密钥有效天数"><el-input-number v-model="form.days" :min="1" :max="365" step-strictly/></el-form-item>
      </el-form>
      <template #footer><el-button :disabled="busy" @click="editor=false">取消</el-button><el-button type="primary" :loading="busy" @click="save">{{form.rotate?'确认重置':form.id?'保存权限':'生成密钥'}}</el-button></template>
    </el-dialog>
    <el-dialog v-model="shown" title="保存智能体密钥" width="500px" :close-on-click-modal="false" :show-close="false" :close-on-press-escape="false" @closed="secret=''">
      <p>完整密钥仅显示这一次。请保存到密钥管理器，切勿发到聊天或提交到代码库。遗失后可重置。</p>
      <pre>{{secret}}</pre>
      <template #footer><el-button @click="copy(secret)">复制密钥</el-button><el-button type="primary" @click="shown=false">已保存，关闭</el-button></template>
    </el-dialog>
  </div>
</template>
<style scoped>
nav,article,.row-actions{display:flex;align-items:center;flex-wrap:wrap;gap:15px}
nav{border-bottom:1px solid var(--line);margin-bottom:20px}
nav button{padding:10px 3px;font-weight:600;border-bottom:3px solid transparent}
nav button[aria-pressed=true]{color:var(--primary);border-color:currentColor}
article{justify-content:space-between;padding:18px 0;border-bottom:1px solid var(--line);overflow-wrap:anywhere}
.row-actions button{color:var(--primary);padding:6px 0}
.row-actions .danger{color:var(--error)}
small,p{color:var(--muted);font-size:14px;font-weight:400;line-height:1.7;margin:6px 0;overflow-wrap:anywhere}
.empty{text-align:center;padding:42px 0}
.guide h3{margin-top:20px}
pre{background:#f1f6ff;color:#163862;border-radius:10px;padding:14px;margin:12px 0;white-space:pre-wrap;overflow-wrap:anywhere;user-select:all}
</style>
