<script setup>
import { Present } from '@element-plus/icons-vue'
import { when } from '../domain.js'
import { useTicket } from '../api/useTicket.js'
import PrizeSummary from '../components/PrizeSummary.vue'
import TicketPickup from '../components/TicketPickup.vue'
import TicketStatus from '../components/TicketStatus.vue'
const {ticket:batch,failure,checking,refresh,invalid,reselect,pickup}=useTicket('/public/batches')
</script>
<template>
  <div class="mobile-flow ticket-page">
    <header class="public-header">
      <div class="public-brand"><Present/> 统一领取凭证</div>
      <router-link to="/">返回首页</router-link>
    </header>
    <main v-if="batch" class="ticket-main">
      <el-result v-if="batch.status==='COMPLETED'" icon="success" title="本批次奖品已领取" :sub-title="'领取时间 '+when(batch.completed_at)"/>
      <template v-else>
        <div class="status-dot">待工作人员核销</div>
        <h1>请向工作人员展示统一领取码</h1>
        <p>{{batch.pickup_department ? batch.activity_name+' · 一键代领' : '已包含本次选定的全部待领取奖品'}}</p>
        <div class="qr-frame"><img :src="batch.qrDataUrl" alt="统一领取二维码"/></div>
        <TicketPickup :pickup="pickup" :checking="checking" @refresh="refresh"/>
        <article>
          <div v-if="batch.pickup_department"><small>部门（旗下公司）</small><b>{{batch.pickup_department}}</b></div>
          <div><small>实际领取人</small><b>{{batch.receiver_name}} · {{batch.receiver_employee_no}}</b></div>
          <div><small>包含奖品</small><b>{{batch.records.length}} 条 / {{batch.records.reduce((sum,item)=>sum+item.quantity,0)}} 件</b></div>
        </article>
        <PrizeSummary :records="batch.records"/>
      </template>
      <TicketPickup v-if="batch.status==='COMPLETED'" :pickup="pickup" :checking="checking" done/>
    </main>
    <TicketStatus v-else :failure="failure" :invalid="invalid" @refresh="refresh" @reselect="reselect"/>
  </div>
</template>
