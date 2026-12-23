<script setup>
import { WarningFilled } from '@element-plus/icons-vue'
import { when } from '../domain.js'

defineProps({ confirmed:Boolean, batch:Boolean, time:String, staff:String })
</script>
<template>
  <section v-if="confirmed" class="new-claim" role="status">
    <el-result icon="success" title="本次核销成功" :sub-title="(batch?'该领取批次已完成':'该奖品已核销')+' · '+when(time)+(staff?' · '+staff:'')">
      <template #extra><el-button type="primary" size="large" @click="$router.push('/staff/scan')">继续扫码</el-button></template>
    </el-result>
  </section>
  <section v-else class="duplicate-claim" role="alert">
    <WarningFilled aria-hidden="true"/>
    <h1>已核销，请勿重复发放</h1>
    <p>{{batch?'该批次':'该奖品'}}已有核销记录，请核对现场交付情况。</p>
    <dl>
      <div><dt>核销时间</dt><dd>{{when(time)}}</dd></div>
      <div v-if="staff"><dt>核销人</dt><dd>{{staff}}</dd></div>
    </dl>
    <el-button size="large" @click="$router.push('/staff/scan')">继续扫码</el-button>
  </section>
</template>
<style scoped>
.new-claim{overflow-wrap:anywhere}
.new-claim :deep(.el-result__title p){color:#07734a;font-weight:700}
.duplicate-claim{padding:32px 18px 24px;background:#fff4f2;border:2px solid #e04841;border-radius:20px;text-align:center;color:#a71916}
.duplicate-claim>svg{display:block;margin:auto;width:60px;height:60px;color:#d32d27}
.duplicate-claim h1{font-size:clamp(20px,5.6vw,25px);margin:14px auto 9px}
.duplicate-claim p{font-size:15px;line-height:1.65;margin:0}
.duplicate-claim dl{background:white;border-radius:12px;margin:20px auto;padding:10px 14px;font-size:14px;color:var(--navy)}
.duplicate-claim dl div{display:flex;justify-content:space-between;gap:10px;padding:6px 0}
.duplicate-claim dt{flex:none;color:var(--muted)}
.duplicate-claim dd{font-weight:600;text-align:right;margin:0;overflow-wrap:anywhere}
.duplicate-claim .el-button{width:100%}
</style>
