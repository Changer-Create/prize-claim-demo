<script setup>
import { computed,ref } from 'vue'
import { fmt } from '../domain.js'
const props=defineProps({data:Array})
const selected=ref(null)
const axisFormat=new Intl.NumberFormat('zh-CN',{notation:'compact',maximumFractionDigits:1})
const ceiling=computed(()=>{
  const max=Math.max(5,...props.data.flatMap(d=>[d.inbound,d.outbound]))
  const step=10**Math.floor(Math.log10(max/5))
  return Math.ceil(max/5/step)*step*5
})
const series=['inbound','outbound']
const points=computed(()=>series.map(key=>props.data.map((d,n)=>[n*100+15,200-d[key]/ceiling.value*200])))
function path(line) {
  return line.map(([x,y],i)=>{
    if(!i) return 'M'+x+' '+y
    const [prevX,prevY]=line[i-1]
    return ' C'+(prevX+44)+' '+prevY+' '+(x-44)+' '+y+' '+x+' '+y
  }).join('')
}
const highlight=computed(()=>props.data[selected.value])
const hasData=computed(()=>props.data.some(d=>d.inbound || d.outbound))
</script>
<template>
  <div class="chart" @mouseleave="selected=null">
    <div class="chart-grid" aria-hidden="true"><div v-for="n in 6" :key="n"><span>{{axisFormat.format((6-n)*ceiling/5)}}</span></div></div>
    <svg v-if="hasData" viewBox="0 0 630 200" preserveAspectRatio="none" role="img" aria-label="最近七天实际入库和出库趋势">
      <defs>
        <linearGradient v-for="(key,i) in series" :id="key" :key="key" x1="0" y1="0" x2="0" y2="1">
          <stop offset="0" :stop-color="i?'#04cdb4':'#1281ff'" stop-opacity=".25"/>
          <stop offset="1" :stop-color="i?'#04cdb4':'#1281ff'" stop-opacity=".025"/>
        </linearGradient>
      </defs>
      <g v-for="(line,n) in points" :key="n">
        <path :d="path(line)+' L615 200 L15 200 Z'" :fill="'url(#'+series[n]+')'"/>
        <path :d="path(line)" :stroke="n?'#04bda9':'#145eff'" fill="none" vector-effect="non-scaling-stroke" stroke-linecap="round" stroke-width="3"/>
      </g>
    </svg>
    <div v-else class="no-trend">近 7 日暂无实物变动</div>
    <button v-for="(d,n) in data" :key="d.d" :aria-label="d.d+' 入库 '+d.inbound+'，出库 '+d.outbound"
      :style="{left:(n*100+15)/6.3+'%'}" @mouseenter="selected=n" @focus="selected=n" @blur="selected=null" @click="selected=n">
      <template v-if="hasData"><i v-for="(key,k) in series" :key="key" :style="{top:points[k][n][1]/2+'%'}" :class="key"/></template>
      <span>{{d.d.slice(5)}}</span>
    </button>
    <div v-if="highlight" class="plot-info" :style="{left:Math.max(18,Math.min(82,(selected*100+15)/6.3))+'%'}">
      <b>{{highlight.d}}</b><br/>入库 {{fmt(highlight.inbound)}} · 出库 {{fmt(highlight.outbound)}}
    </div>
  </div>
</template>
