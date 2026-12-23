<script setup>
import { computed, useId } from 'vue'
import { bannerLines, claimGuide } from '../claimGuide.js'

const props=defineProps({
  title:{type:String,required:true}, code:{type:String,required:true}, activity:Object
})
const id=useId()
const guide=computed(()=>claimGuide(props.activity))
const lines=computed(()=>bannerLines(props.title))
const labelSize=computed(()=>Math.min(lines.value.length===1?33:22, 359/Array.from(lines.value[0]).length))
const labelSpan=computed(()=>Math.max(215, Math.ceil(labelSize.value*Array.from(lines.value[0]).length)+58))
const sticker=import.meta.env.BASE_URL+'stickers/stock.webp'
const stars=[[513,96,11],[735,251,13],[751,225,6],[170,332,11],[678,636,12],[133,577,7],[679,379,7],[510,262,7]]
const petals=[[117,449,-18],[722,504,20]]
// Reuse short rows of vector arcs so the printed border stays sharp.
const waves=Array.from({length:4},(_,row)=>Array.from({length:2},(_,col)=>{
  const x=col*46, y=row*23
  return 'M'+x+' '+y+'q23 0 23 23q0-23 23-23m-46 7q16 0 16 16m-16-9q9 0 9 9m21 0q0-16 16-16m-9 16q0-9 9-9'
}).join('')).join('')
</script>

<template>
  <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 840 1188" width="840" height="1188"
    role="img" :aria-label="title+'扫码领奖指引'" font-family="Microsoft YaHei, PingFang SC, Noto Sans CJK SC, sans-serif"
    fill="#102F5D" stroke-linejoin="round" stroke-linecap="round">
    <title>{{title}} · 扫码领奖</title>
    <desc>{{guide.steps.map(step=>step.join(' ')).join(' ')}} {{guide.note.join(' ')}} 网络连接失败，请联系现场工作人员，用备用纸质版签收。</desc>
    <defs>
      <linearGradient :id="id+'-sky'" x1="0" x2=".23" y1="0" y2="1">
        <stop stop-color="#D5F4FF"/><stop offset=".42" stop-color="#EDF8FF"/><stop offset="1" stop-color="#FFFFFF"/>
      </linearGradient>
      <linearGradient :id="id+'-ink'" x1="0" x2="1" y1="0" y2=".5">
        <stop stop-color="#1A74F3"/><stop offset="1" stop-color="#1341C5"/>
      </linearGradient>
      <path :id="id+'-spark'" d="M0 -1 Q.14 -.14 1 0 Q.14 .14 0 1 Q-.14 .14 -1 0 Q-.14 -.14 0 -1Z"/>
      <path :id="id+'-waves'" :d="waves" fill="none" stroke="#A8DDFB" stroke-width="1.8"/>
      <clipPath :id="id+'-ornaments'">
        <path d="M36 374Q160 395 128 517T36 633M804 582Q663 560 707 444T804 341"/>
        <path d="M-5 1100Q140 1084 201 1197H-5Z M845 1100Q700 1084 639 1197H845Z"/>
      </clipPath>
      <clipPath :id="id+'-trim'"><rect x="36" y="36" width="768" height="1116" rx="32"/></clipPath>
    </defs>
    <rect width="840" height="1188" fill="white"/>
    <rect x="34" y="34" width="772" height="1120" rx="36" :fill="'url(#'+id+'-sky)'" stroke="#1A67D9" stroke-width="4"/>
    <g :clip-path="'url(#'+id+'-trim)'">
      <path d="M35 300Q187 220 388 298T805 281V1154H35Z" fill="white"/>
      <path d="M35 66Q180 13 297 52T526 25H35Z" fill="#B5E8FF"/>
      <circle cx="696" cy="109" r="164" fill="#BCEAFF"/><circle cx="689" cy="115" r="130" fill="none" stroke="#EFFCFF" stroke-width="3"/>
      <path d="M36 339Q173 366 151 503T36 659M804 609Q626 603 683 444T804 308" fill="#E7F7FF"/>
      <g :clip-path="'url(#'+id+'-ornaments)'">
        <use v-for="n in 6" :key="'side'+n" :href="'#'+id+'-waves'" :x="n<=3?44:704" :y="n<=3?362+(n-1)*92:337+(n-4)*92"/>
        <use v-for="x in [40,132,616,708]" :key="x" :href="'#'+id+'-waves'" :x="x" y="1099"/>
      </g>
      <path d="M36 303Q243 409 144 559T36 666M804 285Q643 345 661 460T804 647" stroke="#A7DEFE" stroke-width="2" fill="none"/>
      <rect x="44" y="44" width="752" height="1100" rx="27" fill="none" stroke="#83BFF9" stroke-width="1.65"/>
      <g v-for="([x,y,r],n) in stars" :key="n">
        <use :href="'#'+id+'-spark'" :transform="'translate('+x+' '+y+') scale('+r+')'" :fill="n%3===0?'#2185E9':'#FFAC32'"/>
      </g>
      <g v-for="([x,y,angle],n) in petals" :key="n" :transform="'translate('+x+' '+y+') rotate('+angle+')'">
        <circle r="38" fill="white" stroke="#E0EEFF" stroke-width="2"/>
        <g fill="none" :stroke="n?'#F58D28':'#3076DD'" stroke-width="3.6">
          <path d="M-20 -9H20V1H-20ZM-17 1V19H17V1M0 -8V19"/>
          <path d="M0 -9Q-20 -9 -13 -19Q-5 -25 0 -9Q20 -9 13 -19Q5 -25 0 -9Z"/>
        </g>
      </g>
      <g fill="none" stroke-width="6">
        <path d="M109 362l10 9m574 201 8 13m34 -256 9 -12" stroke="#12B9CA"/>
        <path d="M184 523l-4 12m-91 8 7 10m569 -111 9 -10" stroke="#FFB437"/>
      </g>
    </g>
    <g transform="translate(96 79)">
      <path :d="'M-19 9H'+(labelSpan+19)+'l-12 24 12 25H-19l12-25Z'" fill="#1252BD"/>
      <rect :width="labelSpan" height="52" rx="8" :fill="'url(#'+id+'-ink)'"/>
      <text text-anchor="middle" font-weight="bold" fill="white" :font-size="labelSize">
        <tspan v-for="(line,i) in lines" :key="i" :x="labelSpan/2" :y="(lines.length===1?26:14+i*24)+labelSize*.35">{{line}}</tspan>
      </text>
      <g v-if="lines.length===1 && lines[0].length<=4" fill="#FFE88F">
        <use :href="'#'+id+'-spark'" transform="translate(23 26) scale(9)"/>
        <use :href="'#'+id+'-spark'" transform="translate(192 26) scale(9)"/>
      </g>
    </g>
    <path d="M295 226Q374 214 460 218" stroke="#FFCB56" fill="none" stroke-width="15"/>
    <text x="86" y="220" font-size="89" font-weight="bold" letter-spacing="4">扫码<tspan fill="#125DE3">领奖</tspan></text>
    <text x="92" y="266" font-size="26" font-weight="bold" fill="#2D507F">请用手机扫一扫下方二维码</text>
    <ellipse cx="630" cy="283" rx="93" ry="10" fill="#CDE7FA"/>
    <image :href="sticker" x="505" y="44" width="256" height="256" data-mascot="true"/>
    <g>
      <rect x="225" y="295" width="390" height="389" rx="26" fill="white" stroke="#C5E4FC" stroke-width="2"/>
      <path d="M281 295H251Q225 295 225 321V351 M559 295H589Q615 295 615 321V351 M225 628V658Q225 684 251 684H281 M615 628V658Q615 684 589 684H559" fill="none" stroke="#176DDF" stroke-width="8"/>
      <image :href="code" x="237" y="306.5" width="366" height="366" style="image-rendering:pixelated" data-qr="true"/>
    </g>
    <path d="M107 749V905" stroke="#A8CBF7" stroke-width="3" stroke-dasharray="3 9"/>
    <g v-for="([heading,copy],i) in guide.steps" :key="heading" :transform="'translate(107 '+(743+82*i)+')'">
      <circle r="24" :fill="'url(#'+id+'-ink)'"/>
      <text fill="white" text-anchor="middle" font-family="Arial,sans-serif" font-size="29" font-weight="bold" y="10">{{i+1}}</text>
      <text x="47" y="-4" font-size="26" font-weight="bold">{{heading}}</text>
      <text x="47" y="28" font-size="21.6" fill="#284364">{{copy}}</text>
    </g>
    <g transform="translate(75 965)">
      <rect width="690" height="91" rx="18" fill="#EAF5FF"/>
      <text x="22" y="54" font-size="22" font-weight="bold" fill="#1254BD">{{guide.note[0]}}</text>
      <path d="M155 20V71" stroke="#A7C9ED" stroke-width="2"/>
      <text x="175" y="38" font-size="18.5">{{guide.note[1]}}</text>
      <text x="175" y="67" font-size="18.5">{{guide.note[2]}}</text>
    </g>
    <g transform="translate(420 1104)">
      <path d="M-297 -12q16 -11 32 0m-27 7q11 -8 22 0m-16 7q5 -4 10 0m-18 -22 28 30" stroke="#C7581F" stroke-width="3.6" fill="none"/>
      <text x="21" y="6" text-anchor="middle" font-size="21" font-weight="bold"><tspan fill="#A54414">网络连接失败？</tspan>请联系现场工作人员，用备用纸质版签收</text>
    </g>
  </svg>
</template>
