<script setup>
import { computed,reactive,ref } from 'vue'
import { useRoute,useRouter } from 'vue-router'
import { FullScreen,Lock,User } from '@element-plus/icons-vue'
import { api,saveSession,report } from '../api/client.js'
const router=useRouter(),route=useRoute(),busy=ref('')
const directScan=computed(()=>String(route.query.redirect||'').startsWith('/staff/'))
const form=reactive({username:'',password:''})
async function login(mode){
  if(busy.value) return
  if(!form.username.trim() || !form.password) return ElMessage.warning('请输入账号和密码')
  busy.value=mode
  try {
    const {data}=await api.post('/auth/login',form)
    saveSession(data)
    const redirect=typeof route.query.redirect==='string'?route.query.redirect:''
    const scan=mode==='scan' || data.user.role==='STAFF'
    const fallback=scan?'/staff/scan':'/admin/dashboard'
    const target=redirect.startsWith('/staff/') || (!scan && redirect.startsWith('/admin/')) ? redirect : fallback
    router.replace(target)
  } catch(e){report(e)} finally {busy.value=''}
}
</script>
<template>
  <div class="portal portal-access">
    <header class="public-header"><router-link class="public-brand" to="/"><img src="/box.svg" alt=""/>文创库存</router-link><router-link to="/">返回首页</router-link></header>
    <main class="access">
      <div class="access-graphic" aria-hidden="true"><b>文创库存管理</b><span>物品库存 · 出入库流水 · 活动发放</span></div>
      <section class="panel">
        <div class="portal-intro"><h1>{{directScan?'现场核销登录':'登录文创库存'}}</h1><img src="/stickers/stock.webp" width="90" height="90" alt="抱箱的立小麒"/></div>
        <el-form label-position="top" @submit.prevent="login(directScan?'scan':'admin')">
          <el-form-item label="账号"><el-input v-model="form.username" placeholder="输入账号" size="large" autocomplete="username" :prefix-icon="User"/></el-form-item>
          <el-form-item label="密码"><el-input v-model="form.password" placeholder="输入密码" type="password" size="large" autocomplete="current-password" show-password :prefix-icon="Lock"/></el-form-item>
          <el-button type="primary" size="large" :loading="!!busy" native-type="submit">{{directScan?'登录现场核销':'登录管理后台'}}</el-button>
          <el-button v-if="!directScan" size="large" :disabled="!!busy" :icon="FullScreen" @click="login('scan')">登录现场核销</el-button>
          <router-link v-else class="switch-login" to="/login">切换到管理后台登录</router-link>
        </el-form>
      </section>
    </main>
  </div>
</template>
