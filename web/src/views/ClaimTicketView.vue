<script setup>
import { Present } from '@element-plus/icons-vue'
import { when } from '../domain.js'
import { useTicket } from '../api/useTicket.js'
import TicketPickup from '../components/TicketPickup.vue'
import TicketStatus from '../components/TicketStatus.vue'
const {ticket:record,failure,checking,refresh,invalid,reselect,pickup}=useTicket('/public/claim')
</script>
<template>
  <div class="mobile-flow ticket-page">
    <header class="public-header">
      <div class="public-brand"><Present/> 奖品领取台</div>
      <router-link to="/">返回首页</router-link>
    </header>
    <main v-if="record" class="ticket-main">
      <el-result v-if="record.status==='CLAIMED'" icon="success" title="奖品已领取" :sub-title="'领取时间 '+when(record.claimed_time)"/>
      <TicketStatus v-else-if="record.activity_status!=='ACTIVE' || record.claim_mode!=='STAFF_VERIFY'" invalid failure="活动状态或领取方式已更新，请重新查询" @reselect="reselect"/>
      <template v-else>
        <div class="status-dot">待工作人员核销</div>
        <h1>请向工作人员展示领取码</h1>
        <p>二维码仅用于现场核销，请勿转发给他人</p>
        <div class="qr-frame"><img :src="record.qrDataUrl" alt="领取二维码"/></div>
        <TicketPickup :pickup="pickup" :checking="checking" @refresh="refresh"/>
        <article>
          <div><small>中奖员工</small><b>{{record.employee_name}} · {{record.employee_no}}</b></div>
          <div><small>中奖奖品</small><b>{{record.prize_name}} × {{record.quantity}} {{record.unit}}</b></div>
        </article>
      </template>
      <TicketPickup v-if="record.status==='CLAIMED'" :pickup="pickup" :checking="checking" done/>
    </main>
    <TicketStatus v-else :failure="failure" :invalid="invalid" @refresh="refresh" @reselect="reselect"/>
  </div>
</template>
