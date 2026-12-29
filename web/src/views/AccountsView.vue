<script setup>
import { onMounted, reactive, ref } from 'vue'
import { api, errorMessage, user, saveSession } from '../api/client.js'

const users = ref([])
const loading = ref(false)
const saving = ref(false)
const userDialog = ref(false)
const superDialog = ref(false)
const editingId = ref(null)
const currentUser = user()
const roleLabels = { SUPER_ADMIN: '超级管理员', ADMIN: '次级管理员', STAFF: '工作人员' }
const userForm = reactive({ username: '', displayName: '', role: 'ADMIN', password: '' })
const superForm = reactive({ username: currentUser.username || '', currentPassword: '', newPassword: '', confirmPassword: '' })

async function load() {
  loading.value = true
  try { users.value = (await api.get('/users')).data }
  catch (error) { ElMessage.error(errorMessage(error)) }
  finally { loading.value = false }
}

function openUser(row) {
  editingId.value = row?.id || null
  Object.assign(userForm, row ? { username: row.username, displayName: row.display_name, role: row.role, password: '' } : { username: '', displayName: '', role: 'ADMIN', password: '' })
  userDialog.value = true
}

async function saveUser() {
  if (userForm.username.trim().length<3) return ElMessage.warning('账号至少 3 个字符')
  if (userForm.password && userForm.password.length<10) return ElMessage.warning('密码至少 10 个字符')
  if (!editingId.value && !userForm.password) return ElMessage.warning('请设置初始密码')
  if(editingId.value && userForm.role==='STAFF' && users.value.find(u=>u.id===editingId.value)?.role==='ADMIN'){
    try{await ElMessageBox.confirm('改为工作人员后，该账号名下的全部智能体密钥将永久失效。','确认变更角色？',{confirmButtonText:'确认变更',cancelButtonText:'取消',type:'warning'})}
    catch{return}
  }
  saving.value = true
  try {
    const path = `/users${editingId.value ? `/${editingId.value}` : ''}`
    await api[editingId.value ? 'put' : 'post'](path, userForm)
    ElMessage.success(editingId.value ? '账号已更新' : '账号已创建')
    userDialog.value = false
    await load()
  } catch (error) { ElMessage.error(errorMessage(error)) }
  finally { saving.value = false }
}

async function toggleStatus(row) {
  const action=row.disabled?'恢复':'停用'
  try {
    const explanation=row.disabled?'恢复登录后，已失效的智能体密钥不会恢复。':'现有登录将失效，名下所有智能体密钥将永久停用。'
    await ElMessageBox.confirm('确认'+action+'账号「'+row.username+'」？'+explanation,action+'账号',{type:'warning',confirmButtonText:action,cancelButtonText:'取消'})
    await api.post('/inventory/account-status',{id:row.id,disabled:!row.disabled})
    ElMessage.success('已'+action+'账号')
    await load()
  } catch(e) { if(e!=='cancel'&&e!=='close')ElMessage.error(errorMessage(e)) }
}

async function removeUser(row) {
  try {
    await ElMessageBox.confirm(`确认删除账号“${row.username}”吗？删除后该账号和名下所有智能体将立即失效，历史日志保留。`, '删除账号', { type: 'warning' })
    await api.delete(`/users/${row.id}`)
    ElMessage.success('账号已删除')
    await load()
  } catch (error) { if (error !== 'cancel') ElMessage.error(errorMessage(error)) }
}

function openSuperAccount() {
  Object.assign(superForm, { username: currentUser.username || '', currentPassword: '', newPassword: '', confirmPassword: '' })
  superDialog.value = true
}

async function saveSuperAccount() {
  if (superForm.newPassword && superForm.newPassword.length < 10) return ElMessage.warning('密码至少 10 个字符')
  if (superForm.newPassword && superForm.newPassword !== superForm.confirmPassword) return ElMessage.warning('两次输入的新密码不一致')
  saving.value = true
  try {
    const { data } = await api.put('/account', superForm)
    saveSession(data)
    ElMessage.success('超级管理员账号已更新')
    superDialog.value = false
    setTimeout(() => location.reload(), 400)
  } catch (error) { ElMessage.error(errorMessage(error)) }
  finally { saving.value = false }
}

onMounted(load)
</script>

<template>
  <div>
    <div class="page-heading">
      <div><h1>账号与权限</h1><p>管理次级管理员和现场工作人员账号，密码不会在页面中显示</p></div>
      <div class="actions"><el-button @click="openSuperAccount">修改超级管理员账号</el-button><el-button type="primary" @click="openUser()">新增账号</el-button></div>
    </div>
    <el-alert title="系统仅保留一个超级管理员。次级管理员可管理库存、活动与发放，工作人员仅用于现场核销。" type="info" :closable="false" class="account-tip" />
    <div v-loading="loading" class="panel content-panel">
      <div class="table-wrap">
        <table class="simple-table mobile-rows accounts-list">
          <thead><tr><th>显示名称 / 账号</th><th>账号类型</th><th>权限说明</th><th>操作</th></tr></thead>
          <tbody><tr v-for="row in users" :key="row.id">
            <td><b>{{row.display_name}}</b><small>{{row.username}}</small><span class="chip neutral" v-if="row.disabled">已停用</span></td>
            <td><span class="chip" :class="row.role==='STAFF'?'neutral':'plus'">{{roleLabels[row.role]}}</span></td>
            <td>{{row.role==='SUPER_ADMIN'?'全部权限及账号管理':row.role==='ADMIN'?'库存、活动、名单、核销、卡券和本人智能体管理':'扫码和现场核销'}}</td>
            <td class="row-actions">
              <template v-if="row.role!=='SUPER_ADMIN'"><button @click="openUser(row)">编辑</button><button @click="toggleStatus(row)">{{row.disabled?'恢复':'停用'}}</button><button class="danger" @click="removeUser(row)">删除</button></template>
              <span v-else>唯一账号</span>
            </td>
          </tr></tbody>
        </table>
        <p v-if="!users.length && !loading" class="no-results">暂无账号</p>
      </div>
    </div>

    <el-dialog v-model="userDialog" :title="editingId ? '编辑账号' : '新增账号'" width="500px">
      <el-form label-position="top">
        <div class="form-row"><el-form-item label="登录账号" required><el-input v-model="userForm.username" autocomplete="off" /></el-form-item><el-form-item label="显示名称" required><el-input v-model="userForm.displayName" /></el-form-item></div>
        <el-form-item label="账号类型" required><el-select v-model="userForm.role" style="width:100%"><el-option label="次级管理员" value="ADMIN" /><el-option label="工作人员" value="STAFF" /></el-select></el-form-item>
        <el-form-item :label="editingId ? '重置密码（留空则不修改）' : '初始密码'" :required="!editingId"><el-input v-model="userForm.password" type="password" show-password autocomplete="new-password" /></el-form-item>
      </el-form>
      <template #footer><el-button @click="userDialog = false">取消</el-button><el-button type="primary" :loading="saving" @click="saveUser">保存</el-button></template>
    </el-dialog>

    <el-dialog v-model="superDialog" title="修改超级管理员账号" width="500px">
      <el-form label-position="top">
        <el-form-item label="新账号名" required><el-input v-model="superForm.username" autocomplete="off" /></el-form-item>
        <el-form-item label="当前密码" required><el-input v-model="superForm.currentPassword" type="password" show-password autocomplete="current-password" /></el-form-item>
        <el-form-item label="新密码（留空则不修改）"><el-input v-model="superForm.newPassword" type="password" show-password autocomplete="new-password" /></el-form-item>
        <el-form-item label="确认新密码"><el-input v-model="superForm.confirmPassword" type="password" show-password autocomplete="new-password" /></el-form-item>
      </el-form>
      <template #footer><el-button @click="superDialog = false">取消</el-button><el-button type="primary" :loading="saving" @click="saveSuperAccount">确认修改</el-button></template>
    </el-dialog>
  </div>
</template>

<style scoped>
.account-tip { margin-bottom: 18px; }
.protected-account { color: var(--muted); font-size: 13px; }
</style>
