<script setup>
import { onMounted,ref,reactive } from 'vue'
import { useRoute } from 'vue-router'
import { CreditCard } from '@element-plus/icons-vue'
import { api,report } from '../api/client.js'
import { when } from '../domain.js'
const token=useRoute().params.token||'default'
const base='/cards/public/'+token
const info=ref(null),busy=ref(false),cards=ref([]),revealed=ref(new Set())
const form=reactive({employeeName:'',employeeNo:''})
onMounted(async()=>{
  try{info.value=(await api.get(base)).data}
  catch(e){info.value={ready:false,message:'领取入口暂不可用'};report(e)}
})
async function query(){
  if(busy.value) return
  if(!form.employeeName || !form.employeeNo) return ElMessage.warning('请填写姓名和工号')
  busy.value=true
  try{cards.value=(await api.post(base+'/query',form)).data.cards}
  catch(e){report(e)}finally{busy.value=false}
}
function reset(){cards.value=[];form.employeeName='';form.employeeNo='';revealed.value.clear()}
async function copy(v){try{await navigator.clipboard.writeText(v);ElMessage.success('已复制，请注意保密')}catch{ElMessage.warning('请手动复制')}}
</script>
<template>
  <div class="mobile-flow">
    <header class="public-header"><router-link class="public-brand" to="/"><CreditCard/>京东卡领取</router-link><router-link to="/">返回首页</router-link></header>
    <main class="query-main" v-loading="!info">
      <div class="query-intro"><img class="mascot" :src="cards.length?'./stickers/done.webp':'./stickers/hello.webp'" alt="" width="104" height="104"/>
        <h1>{{info?.name||'京东卡领取'}}</h1><p v-if="info && !info.ready">{{info.message}}</p></div>
      <form v-if="info?.ready && !cards.length" class="query-form" @submit.prevent="query">
        <label for="card-user">姓名</label><el-input id="card-user" size="large" autocomplete="off" v-model.trim="form.employeeName" placeholder="请输入姓名" maxlength="100"/>
        <label for="card-no">工号</label><el-input id="card-no" size="large" autocomplete="off" v-model.trim="form.employeeNo" placeholder="请输入工号" maxlength="80"/>
        <el-button native-type="submit" type="primary" :loading="busy" size="large">查询我的京东卡</el-button>
        <small>查询将留下领取记录，请妥善保管卡号和卡密。</small>
      </form>
      <template v-if="cards.length">
        <section v-for="(card,index) in cards" :key="card.id" class="panel card-row">
          <h3>京东卡 {{index+1}}</h3>
          <div class="detail-row"><span>卡号</span><b>{{card.cardNumber}}</b><el-button link type="primary" @click="copy(card.cardNumber)">复制</el-button></div>
          <div class="detail-row"><span>卡密</span><b>{{revealed.has(card.id)?card.cardPassword:'•••• •••• ••••'}}</b>
            <el-button link @click="revealed.has(card.id)?revealed.delete(card.id):revealed.add(card.id)">{{revealed.has(card.id)?'隐藏':'查看'}}</el-button>
            <el-button link type="primary" @click="copy(card.cardPassword)">复制</el-button>
          </div><p class="hint">首次查看 {{when(card.firstViewedAt)}}</p>
        </section><el-button class="full-action" @click="reset">清除并返回</el-button>
      </template>
    </main>
  </div>
</template>
