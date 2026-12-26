<script setup>
import {computed,ref,watch} from 'vue'
const props=defineProps({page:Number,total:Number,size:Number,loading:Boolean})
const emit=defineEmits(['go'])
const last=computed(()=>Math.max(1,Math.ceil(props.total/props.size)))
const target=ref(props.page)
watch(()=>props.page,n=>{target.value=n})
function jump(){
  const n=Math.trunc(Number(target.value))
  target.value=n>0?Math.min(n,last.value):props.page
  emit('go',target.value)
}
</script>
<template>
  <form class="roster-pager" aria-label="名单翻页" @submit.prevent="jump">
    <span>第 {{page}} / {{last}} 页</span>
    <div>
      <button type="button" :disabled="loading||page===1" @click="emit('go',page-1)">上一页</button>
      <button type="button" :disabled="loading||page===last" @click="emit('go',page+1)">下一页</button>
      <input v-model="target" aria-label="目标页码" inputmode="numeric" maxlength="8" :disabled="loading"/>
      <button :disabled="loading">跳转</button>
    </div>
  </form>
</template>
<style scoped>
form,div{display:flex;align-items:center;gap:8px}
form{justify-content:space-between;flex-wrap:wrap;font-size:14px;color:var(--muted);margin:14px 0}
button,input{font:inherit;border:1px solid var(--line);border-radius:7px;background:white;color:var(--primary);padding:6px 10px}
button{cursor:pointer}button:hover:enabled{background:var(--red-soft)}
button:disabled{color:var(--muted);opacity:.6;cursor:default}
input{color:var(--navy);text-align:center;width:60px;padding-inline:3px}
@media(max-width:520px){form{font-size:13px}div{gap:4px}button{padding:7px}input{width:44px}}
</style>
