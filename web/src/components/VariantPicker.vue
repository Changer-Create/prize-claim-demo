<script setup>
import { computed } from 'vue'
import { choices } from '../products.js'
import { mayApply,buttonLabel } from '../shop.js'
const props=defineProps({group:Object,picks:Object,request:Boolean,locked:Boolean})
const emit=defineEmits(['pick'])
const steps=computed(()=>choices(props.group,props.picks))
function hint(rows){
  const usable=rows.filter(mayApply)
  if(!usable.length)return rows.some(v=>v.enabled)?'已领完':buttonLabel(rows[0])
  return '余 '+usable.reduce((n,v)=>n+v.available,0)
}
</script>
<template>
  <div class="variant-picker">
    <fieldset v-for="{k,label,options} in steps" :key="k" :disabled="locked">
      <legend>{{k==='spec'?'款式 / 规格':label}}</legend>
      <div class="options">
        <button v-for="{value,rows} in options" :key="value" type="button"
          :aria-pressed="picks[k]===value" :disabled="request&&!rows.some(mayApply)"
          @click="emit('pick',k,value)">
          {{value||'标准款'}} <small>{{hint(rows)}}</small>
        </button>
      </div>
    </fieldset>
  </div>
</template>
<style scoped>
.variant-picker{display:grid;gap:12px;min-width:0;margin:4px 0 12px}
fieldset{min-width:0;border:0;padding:0;margin:0}
legend{font-size:14px;font-weight:600;margin-bottom:6px;color:#25436a}
.options{display:flex;flex-wrap:wrap;gap:7px}
.options button{border:1px solid #d6e1f2;border-radius:8px;padding:8px 10px;min-height:38px;font-weight:600;font-size:14px;overflow-wrap:anywhere;background:#fff;color:#183454}
.options small{font-size:12px;font-weight:400;opacity:.84}
.options button[aria-pressed=true]{background:#eaf2ff;border-color:#155af4;color:#155af4}
.options button:disabled{background:#f4f6fa;color:#77859c;cursor:not-allowed}
</style>
