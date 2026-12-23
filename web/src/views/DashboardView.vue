<script setup>
import { computed,ref } from 'vue'
import { useRouter } from 'vue-router'
import { ArrowRight, Download, Upload } from '@element-plus/icons-vue'
import { useStock } from '../api/useStock.js'
import { fmt, kinds, tone, when, deltaText } from '../domain.js'
import Layers from '../components/Layers.vue'
import TrendChart from '../components/TrendChart.vue'
import StockMove from '../components/StockMove.vue'
const {data,enabled,low,loading,failed,load}=useStock()
const movement=ref()
const router=useRouter()
const total=k=>enabled.value.reduce((n,i)=>n+i[k],0)
const stats=computed(()=>[
  ['物品种类',enabled.value.length,''],
  ['实物库存',total('on_hand'),''],
  ['活动预留',total('reserved'),'reserved'],
  ['低库存',low.value.length,'low']
])
function show(mode){
  if (!enabled.value.length) {
    ElMessage.info('先建立物品档案，即可登记出入库')
    return router.push('/admin/inventory?new=1')
  }
  movement.value.open(mode)
}
</script>

<template>
  <section v-loading="loading" class="dashboard">
    <el-alert v-if="failed" type="error" :closable="false" :title="failed" show-icon/>
    <template v-else>
      <div class="overview-banner">
        <h1>库存概览</h1>
        <div class="actions move-actions">
          <el-button @click="show('COUNT')"><Layers/>盘点</el-button>
          <el-button :icon="Upload" @click="show('OUT')">出库</el-button>
          <el-button :icon="Download" @click="show('IN')">入库</el-button>
        </div>
        <div class="measures" :class="{'large-totals':stats.some(s=>s[1]>=100000)}">
          <router-link v-for="[title,v,filter] in stats" :key="title" :to="{path:'/admin/inventory',query:filter?{mode:filter}:{}}">
            <strong :class="{long:String(v).length>5}">{{fmt(v)}}</strong><span>{{title}}</span>
          </router-link>
        </div>
      </div>
      <div v-if="!loading && !enabled.length" class="panel starter">
        <div><h2>建立第一份物品档案</h2><p>填入目前实存数量。只有勾选“可作奖品”的物品才能加入中奖名单。</p></div>
        <div class="actions"><el-button @click="router.push('/admin/inventory?import=1')">批量导入</el-button><el-button type="primary" @click="router.push('/admin/inventory?new=1')">新增物品</el-button></div>
      </div>
      <div class="dashboard-pair">
        <div class="panel overview-chart">
          <header class="panel-title"><h2>近 7 日出入库</h2><div class="legend"><i/>入库<i/>出库</div></header>
          <TrendChart :data="data.trend"/>
        </div>
        <div class="panel alert-list">
          <header class="panel-title"><h2>低库存提醒</h2><router-link class="link-btn" to="/admin/inventory?mode=low">查看全部<ArrowRight/></router-link></header>
          <router-link to="/admin/inventory?mode=low" class="alert-summary">
            <img v-if="low.length" src="/stickers/check.webp" alt="立小麒检查库存" width="94" height="94"/>
            <img v-else src="/stickers/done.webp" alt="立小麒确认完成" width="94" height="94"/>
            <span v-if="low.length"><b>{{low.length}}</b> 种物品需要补货</span>
            <span v-else>{{enabled.length?'目前无需补货':'暂无低库存提醒'}}</span>
          </router-link>
          <router-link v-for="i in low.slice(0,3)" :key="i.id" class="alert-row" :class="{'wide-amount':i.threshold>=10000}" :to="'/admin/inventory?item='+i.id">
            <b :title="i.name">{{i.name}}</b>
            <i><span :style="{width:(i.available/Math.max(1,i.threshold))*100+'%'}"></span></i>
            <span>可用 <strong>{{fmt(i.available)}}</strong> / 预警值 {{fmt(i.threshold)}}</span>
          </router-link>
          <div v-if="!low.length" class="overview-links">
            <router-link to="/admin/activities">进行中活动<b>{{data.events}} 场</b></router-link>
            <router-link to="/admin/stocks">未结束活动待领<b>{{data.waiting}} 条</b></router-link>
            <router-link to="/admin/cards">京东卡已查看<b>{{data.cards.viewed}} / {{data.cards.total}} 张</b></router-link>
          </div>
        </div>
      </div>
      <div class="panel overview-ledger">
        <header class="panel-title"><h2>最近流水</h2><router-link class="link-btn" to="/admin/ledger">查看全部<ArrowRight/></router-link></header>
        <div class="table-wrap">
          <table class="simple-table">
            <thead><tr><th>时间</th><th>物品名称</th><th>类型</th><th>数量变化</th><th>结存</th><th>操作人</th></tr></thead>
            <tbody>
              <tr v-for="m in data.recent.slice(0,5)" :key="m.id">
                <td>{{when(m.created_at)}}</td><td><i class="dot" :class="tone(m)"></i><router-link :to="'/admin/ledger?item='+m.item_id">{{m.item_name}}</router-link></td>
                <td><span class="chip" :class="tone(m)">{{kinds[m.kind]}}</span></td>
                <td><b :class="tone(m)">{{deltaText(m)}}</b></td><td><span class="mobile-balance">结存 </span>{{fmt(m.balance)}} {{m.unit}}</td><td>{{m.actor}}</td>
              </tr>
            </tbody>
          </table>
        </div>
        <div v-if="!data.recent.length" class="no-results">暂无出入库记录</div>
      </div>
      <StockMove ref="movement" :items="enabled" @saved="load"/>
    </template>
  </section>
</template>
