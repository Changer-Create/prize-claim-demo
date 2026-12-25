<script setup>
import { OfficeBuilding, User } from '@element-plus/icons-vue'
defineProps({pickup:{type:Object,required:true},checking:Boolean,done:Boolean})
defineEmits(['refresh'])
</script>
<template>
  <div class="ticket-options" :class="{done}">
    <el-button v-if="!done" :loading="checking" @click="$emit('refresh')">刷新领取状态</el-button>
    <el-button v-if="pickup.department || pickup.verify" type="primary" :plain="!done" :icon="OfficeBuilding"
      :disabled="checking" @click="pickup.open(pickup.verify?'verify':'department')">{{pickup.verify?'验证身份后代领':'一键代领'}}</el-button>
    <el-button v-if="pickup.manual" :icon="User" type="primary" :plain="!done || !!pickup.department"
      :disabled="checking" @click="pickup.open('manual')">按姓名和工号代领</el-button>
    <small v-if="pickup.department || pickup.manual">可继续帮{{pickup.department?'同部门':''}}同事代领，只显示仍未领取的奖品</small>
  </div>
</template>
<style scoped>
.ticket-options {display:flex;justify-content:center;align-items:center;flex-wrap:wrap;gap:10px;margin:-5px 0 20px}
.ticket-options.done {margin:4px 0 14px}
.ticket-options .el-button {min-height:42px;margin:0;padding:0 13px}
.ticket-options.done .el-button {min-width:176px;font-weight:600}
.ticket-options small {display:block;width:100%;color:#516888;line-height:1.6;font-size:13px}
@media(max-width:370px) {.ticket-options .el-button{padding:0 9px}}
</style>
