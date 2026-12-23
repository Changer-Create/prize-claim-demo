<script setup>
import { computed } from 'vue'
import { groupPrizes } from '../department.js'
const props=defineProps({records:{type:Array,required:true},title:{type:String,default:'应领奖品汇总'}})
const groups=computed(()=>groupPrizes(props.records))
const total=computed(()=>groups.value.reduce((n,r)=>n+r.quantity,0))
</script>
<template>
  <section v-if="groups.length" class="prize-summary" :aria-label="title">
    <header><h3>{{title}}</h3><span>{{groups.length}} 种 · {{total}} 件</span></header>
    <ul>
      <li v-for="entry in groups" :key="entry.key">
        <span>{{entry.name}}</span><b>× {{entry.quantity}} {{entry.unit}}</b>
      </li>
    </ul>
  </section>
</template>
<style scoped>
.prize-summary {margin:18px 0;padding:16px 18px;background:#fff;border:1px solid #d4e5ff;border-radius:16px;
  text-align:left;box-shadow:0 5px 22px #165db008;color:var(--navy)}
.prize-summary header,.prize-summary li {display:flex;justify-content:space-between;align-items:baseline;gap:8px;flex-wrap:wrap}
.prize-summary h3 {margin:0;font-size:16px}
.prize-summary header span {font-size:13px;color:var(--muted);white-space:nowrap}
.prize-summary ul {margin:10px 0 0;padding:0;list-style:none}
.prize-summary li {padding:11px 0;font-size:15px;border-top:1px solid var(--line)}
.prize-summary li:last-child {padding-bottom:0}
.prize-summary li span {flex:1;min-width:100px;overflow-wrap:anywhere}
.prize-summary li b {color:var(--primary);font-size:16px;overflow-wrap:anywhere}
</style>
