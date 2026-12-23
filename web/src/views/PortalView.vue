<script setup>
import { Box, ArrowRight, Present, CreditCard, FullScreen } from '@element-plus/icons-vue'
import { signedIn, user } from '../api/client.js'
</script>
<template>
  <div class="portal portal-home">
    <header class="public-header">
      <div class="public-brand"><img src="/box.svg" alt=""/>文创库存</div>
      <router-link class="link-btn scan-link" to="/staff/scan"><FullScreen/>现场核销</router-link>
    </header>
    <main>
      <section class="home-banner">
        <h1>文创库存管理</h1>
        <p>物品管理、出入库与活动发放</p>
        <router-link class="enter-link" :to="signedIn() && user().role!=='STAFF'?'/admin/dashboard':'/login'">
          <Box/>{{signedIn() && user().role!=='STAFF'?'进入管理后台':'登录管理后台'}}<ArrowRight/>
        </router-link>
      </section>
      <div class="employee-heading">
        <img src="/stickers/hello.webp" width="76" height="76" alt="挥手的立小麒"/>
        <h2>员工领取</h2>
      </div>
      <div class="employee-options">
        <router-link class="portal-option" to="/global-claim"><span><Present/></span><div><h3>实物奖品查询</h3><p>本人领取或同部门一键代领</p></div><ArrowRight/></router-link>
        <router-link class="portal-option" to="/cards"><span><CreditCard/></span><div><h3>京东卡领取</h3><p>按批次查询，逐张查看卡密并确认领取</p></div><ArrowRight/></router-link>
      </div>
    </main>
  </div>
</template>
