<script setup>
import {computed,ref,watch,onMounted,onBeforeUnmount} from 'vue'
import {ArrowLeft,ArrowRight,Picture} from '@element-plus/icons-vue'

const props=defineProps({photos:Array,images:Object,title:String,large:Boolean,paused:Boolean,failed:Boolean,initial:String})
const emit=defineEmits(['open'])
const root=ref(),visible=ref(false),hover=ref(false),focus=ref(false),index=ref(0),direction=ref(1)
const current=computed(()=>props.photos[index.value])
const many=computed(()=>props.photos.length>1)
let timer,observer,start,swiped=false
const motion=window.matchMedia('(prefers-reduced-motion: reduce)')
function schedule(){
  clearTimeout(timer)
  if(!many.value||props.large||props.paused||!visible.value||document.hidden||motion.matches||hover.value||focus.value||start)return
  timer=setTimeout(()=>{
    if(props.images[props.photos[(index.value+1)%props.photos.length]])step(1)
    else schedule()
  },4500)
}
function step(delta){
  if(!many.value)return
  direction.value=delta
  index.value=(index.value+delta+props.photos.length)%props.photos.length
  schedule()
}
function begin(e){
  swiped=false
  if(!many.value||!e.isPrimary||e.button!==0)return
  start={x:e.clientX,y:e.clientY,id:e.pointerId}
  e.currentTarget.setPointerCapture(e.pointerId)
  clearTimeout(timer)
}
function cancel(){start=null;schedule()}
function end(e){
  if(start?.id!==e.pointerId)return
  const dx=e.clientX-start.x,dy=e.clientY-start.y
  start=null
  swiped=Math.abs(dx)>28&&Math.abs(dx)>Math.abs(dy)
  if(swiped)step(dx<0?1:-1)
  else schedule()
}
watch([()=>props.photos.join(),()=>props.initial],()=>{
  index.value=Math.max(0,props.photos.indexOf(props.initial))
  schedule()
},{immediate:true})
watch([visible,hover,focus,()=>props.paused],schedule)
onMounted(()=>{
  if(props.large)return
  observer=new IntersectionObserver(entries=>visible.value=entries[0].isIntersecting)
  observer.observe(root.value)
  document.addEventListener('visibilitychange',schedule)
  motion.addEventListener('change',schedule)
})
onBeforeUnmount(()=>{
  observer?.disconnect()
  clearTimeout(timer)
  document.removeEventListener('visibilitychange',schedule)
  motion.removeEventListener('change',schedule)
})
</script>
<template>
  <div ref="root" class="slides" :class="{large}" @pointerenter="e=>hover=e.pointerType==='mouse'" @pointerleave="hover=false"
    @focusin="focus=true" @focusout="focus=false" @keydown.left.prevent="step(-1)" @keydown.right.prevent="step(1)">
    <component :is="large?'div':'button'" class="surface" :aria-label="'查看'+title" :tabindex="large&&!many?-1:0"
      @pointerdown="begin" @pointerup="end" @pointercancel="cancel" @click="!large&&!swiped&&emit('open',current)">
      <Transition :name="direction>0?'next':'prev'">
        <img v-if="images[current]" :key="current" :src="images[current]" :alt="title" draggable="false" decoding="async"/>
      </Transition>
      <span v-if="!images[current]" class="placeholder"><Picture/>{{!current?'暂无图片':failed?'图片加载失败':'加载中…'}}</span>
    </component>
    <template v-if="many">
      <button class="back" type="button" aria-label="上一张" @click="step(-1)"><ArrowLeft/></button>
      <button class="forward" type="button" aria-label="下一张" @click="step(1)"><ArrowRight/></button>
      <span class="counter">{{index+1}} / {{photos.length}}</span>
    </template>
  </div>
</template>
<style scoped>
.slides{position:relative;overflow:hidden;isolation:isolate}
.large{width:100%;height:min(52dvh,420px);border-radius:14px;background:#f3f7ff}
.surface,.surface img{position:absolute;inset:0;width:100%;height:100%;object-fit:contain;user-select:none}
.surface{display:grid;place-items:center;touch-action:pan-y pinch-zoom;cursor:inherit}
.surface img,.counter{pointer-events:none}
.placeholder{display:grid;justify-items:center;color:#7f94ad;font-size:13px}
.placeholder svg{width:32px}
.back,.forward,.counter{position:absolute;background:#112b526b;color:white;border-radius:20px}
.back,.forward{width:30px;height:30px;top:50%;transform:translateY(-50%);display:grid;place-items:center}
.back{left:5px}.forward{right:5px}
.large button{height:39px;width:39px}
button svg{width:55%}
.counter{bottom:6px;right:7px;padding:2px 8px;font-size:12px;font-variant-numeric:tabular-nums}
@media(hover:hover){.slides:not(.large,.slides:hover,:focus-within) button:is(.back,.forward){opacity:0}}
@media(prefers-reduced-motion:no-preference){
  .next-enter-active,.prev-enter-active,.next-leave-active,.prev-leave-active{transition:transform .29s ease}
  .next-enter-from,.prev-leave-to{transform:translateX(100%)}
  .prev-enter-from,.next-leave-to{transform:translateX(-100%)}
}
</style>
