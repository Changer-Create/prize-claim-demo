<script setup>
defineProps({failure:String})
defineEmits(['refresh'])
</script>
<template>
  <div v-if="failure" class="no-results fail" role="alert">
    <img class="mascot" src="/stickers/check.webp" width="108" height="108" alt=""/>
    <div>{{failure}}</div>
    <el-button @click="$emit('refresh')">重新核对</el-button>
  </div>
  <div v-else class="no-results" role="status">正在核对凭证…</div>
</template>
