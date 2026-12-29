<script setup>
import { computed, provide, ref, watch } from 'vue'
import { useRoute, useRouter } from 'vue-router'
import { Connection, Box, Calendar, Checked, Close, CreditCard, DataAnalysis, Expand, Fold, FullScreen, List, Present, Refresh, Shop, Switch, SwitchButton, User, Van } from '@element-plus/icons-vue'
import { api, logout, report, user } from '../api/client.js'
import { roleName } from '../domain.js'
import Layers from '../components/Layers.vue'

const route = useRoute(), router=useRouter(), me=user()
const sections = [
  {title:'库存管理', links:[['dashboard','库存概览',DataAnalysis],['inventory','物品库存',Box],['showcase','文创橱窗',Shop],['ledger','出入库流水',Switch]]},
  {title:'活动与发放', links:[['activities','活动管理',Calendar],['winners','中奖名单',Present],['stocks','活动预留',Layers],['claims','领取记录',List],['reconciliation','自动对账中心',Checked],['mailing','邮寄登记',Van],['cards','京东卡管理',CreditCard],['/staff/scan','现场核销',FullScreen]]},
  ...(me.role==='SUPER_ADMIN' ? [{title:'系统',links:[['accounts','账号管理',User],['agents','开放平台',Connection]]}] : [])
]
const group=computed(()=>sections.find(s=>s.links.some(l=>l[1]===route.meta.title))?.title)
const showMenu=ref(false), collapsed=ref(false), refreshKey=ref(0)
const activities=ref([]), active=ref(Number(sessionStorage.getItem('active_activity_id')) || null)
const selected=computed(()=>activities.value.find(i=>i.id===active.value))
const activityBusy=ref(false), activityError=ref(false), eventsReady=ref(false)
let loadSequence=0
function toggle(){
  if (window.matchMedia('(max-width: 900px)').matches) showMenu.value=!showMenu.value
  else collapsed.value=!collapsed.value
}
async function loadActivities(preferredId) {
  const current=++loadSequence
  activityBusy.value=true
  try {
    const data=(await api.get('/activities')).data
    if (current!==loadSequence) return
    activities.value=data
    eventsReady.value=true
    activityError.value=false
    const id=Number(preferredId || active.value)
    active.value=data.some(i=>i.id===id) ? id : data[0]?.id
  } catch(e) {
    if(current===loadSequence){activityError.value=true;report(e)}
  } finally {if(current===loadSequence) activityBusy.value=false}
}
function goEvent(id,view='winners') {
  active.value=id
  router.push('/admin/'+view)
}
function refresh() {
  if (route.meta.event) eventsReady.value=false
  if (route.meta.event || route.path==='/admin/activities') loadActivities()
  refreshKey.value++
}
watch(active,v=>v ? sessionStorage.setItem('active_activity_id',String(v)) : sessionStorage.removeItem('active_activity_id'))
watch(()=>route.path,()=>{
  showMenu.value=false
  if (route.meta.event) eventsReady.value=false
  if (route.meta.event || route.path==='/admin/activities') loadActivities()
},{immediate:true})
provide('events',{activities,active,selected,activityBusy,loadActivities,goEvent})
</script>

<template>
  <div class="shell" :class="{'menu-open':showMenu,compact:collapsed}" @keydown.esc="showMenu=false">
    <button v-if="showMenu" aria-label="关闭导航" class="backdrop" @click="showMenu=false"></button>
    <aside class="rail">
      <router-link class="brand" to="/admin/dashboard"><img :src="'./box.svg'" alt="" /><b>文创库存</b></router-link>
      <button class="icon-btn close-menu" aria-label="收起导航" @click="showMenu=false"><Close/></button>
      <nav>
        <section v-for="s in sections" :key="s.title">
          <h3>{{ s.title }}</h3>
          <router-link v-for="[path,label,Icon] in s.links" :key="path" :to="path.startsWith('/') ? path : '/admin/'+path" :title="label" @click="showMenu=false">
            <component :is="Icon"/><span>{{ label }}</span>
          </router-link>
        </section>
      </nav>
      <footer>
        <span class="avatar"><User/></span>
        <div><b>{{ me.displayName }}</b><small v-if="me.displayName!==roleName[me.role]">{{ roleName[me.role] }}</small></div>
        <button class="icon-btn" title="退出登录" aria-label="退出登录" @click="logout"><SwitchButton/></button>
      </footer>
    </aside>
    <main class="workspace">
      <header class="topbar">
        <button class="icon-btn" aria-label="切换导航" @click="toggle"><Expand v-if="collapsed"/><Fold v-else/></button>
        <div class="crumb"><span>{{group}}</span><i>/</i><b>{{route.meta.title}}</b></div>
        <div class="top-tools">
          <button class="link-btn" title="刷新" aria-label="刷新" @click="refresh"><Refresh/><span>刷新</span></button>
          <router-link class="link-btn" to="/staff/scan"><FullScreen/>现场核销</router-link>
        </div>
      </header>
      <section class="content">
        <div v-if="route.meta.event" class="event-select">
          <span>当前活动</span>
          <el-select v-model="active" :loading="activityBusy" placeholder="选择活动" filterable aria-label="选择活动">
            <el-option v-for="a in activities" :key="a.id" :value="a.id" :label="a.name"/>
          </el-select>
          <router-link to="/admin/activities">活动管理</router-link>
        </div>
        <div v-if="route.meta.event && !eventsReady" class="panel empty-panel">
          <span v-if="activityBusy">正在加载活动…</span>
          <el-button v-else-if="activityError" @click="loadActivities()">重新加载活动</el-button>
        </div>
        <router-view v-else v-slot="{ Component }">
          <component :is="Component" :key="route.path + ':' + refreshKey + (route.meta.event ? ':'+active : '')"/>
        </router-view>
      </section>
    </main>
  </div>
</template>
