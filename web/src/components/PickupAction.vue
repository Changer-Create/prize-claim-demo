<script setup>
import { useId } from 'vue'
import { OfficeBuilding } from '@element-plus/icons-vue'
defineProps({disabled:Boolean})
defineEmits(['open'])
const hintId=useId()
</script>
<template>
  <div class="pickup-action">
    <el-button type="primary" plain size="large" native-type="button" :icon="OfficeBuilding"
      :disabled="disabled" :aria-describedby="hintId" @click="$emit('open')">一键代领</el-button>
    <span :id="hintId">可帮同部门同事一键代领</span>
  </div>
</template>
<style scoped>
.pickup-action {display:flex;align-items:center;justify-content:center;gap:8px 14px;flex-wrap:wrap;margin:14px 0 0}
.pickup-action .el-button {width:auto;min-height:42px;margin:0;padding:0 15px;font-weight:600}
.pickup-action span {font-size:13px;line-height:1.55;color:#52698b}
@media(max-width:365px){
  .pickup-action {gap:7px}
  .pickup-action .el-button {padding:0 8px;font-size:14px}
  .pickup-action span {font-size:12px}
}
</style>
