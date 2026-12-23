<script setup>
defineProps({failure:String,invalid:Boolean,staff:Boolean})
defineEmits(['refresh','reselect'])
</script>
<template>
  <div v-if="failure" class="no-results fail" role="alert">
    <img class="mascot" src="/stickers/check.webp" width="108" height="108" alt=""/>
    <div>{{failure}}</div>
    <template v-if="invalid && staff">
      <p>请勿发放，请让领取人重新选择奖品并出示新码。</p>
      <el-button type="primary" @click="$router.replace('/staff/scan')">重新扫码</el-button>
    </template>
    <el-button v-else-if="invalid" type="primary" @click="$emit('reselect')">重新选择奖品</el-button>
    <el-button v-else @click="$emit('refresh')">重新核对</el-button>
  </div>
  <div v-else class="no-results" role="status">正在核对凭证…</div>
</template>
<style scoped>
.fail[role=alert] p{color:#b02221;font-weight:600;line-height:1.6;margin:10px auto 0}
</style>
