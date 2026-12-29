import { createRouter, createWebHashHistory } from 'vue-router'
import { user, signedIn } from './api/client.js'

const winners = () => import('./views/RecordsView.vue')
const employee = () => import('./views/EmployeeQueryView.vue')
const staff = { auth: true, title: '现场核销' }
const routes = [
  { path: '/', component: () => import('./views/PortalView.vue') },
  { path: '/login', component: () => import('./views/LoginView.vue'), meta: {title:'登录'} },
  { path: '/admin', component: () => import('./layouts/AdminLayout.vue'), redirect:'/admin/dashboard',
    meta: { auth: true, admin: true }, children: [
      { path: 'dashboard', component: () => import('./views/DashboardView.vue'), meta:{title:'库存概览'} },
      { path: 'inventory', component: () => import('./views/InventoryView.vue'), meta:{title:'物品库存'} },
      { path: 'showcase', component: () => import('./views/ShowcaseView.vue'), meta:{title:'文创橱窗'} },
      { path: 'ledger', component: () => import('./views/LedgerView.vue'), meta:{title:'出入库流水'} },
      { path: 'mailing', component: () => import('./views/MailingView.vue'), meta:{title:'邮寄登记'} },
      { path: 'activities', component: () => import('./views/ActivitiesView.vue'), meta:{title:'活动管理'} },
      { path: 'winners', component: winners, props: {mode:'winners'}, meta:{title:'中奖名单',event:true} },
      { path: 'stocks', component: winners, props: {mode:'stocks'}, meta:{title:'活动预留',event:true} },
      { path: 'reconciliation', component: () => import('./views/ReconciliationView.vue'), meta:{title:'自动对账中心',event:true} },
      { path: 'claims', component: () => import('./views/ClaimsView.vue'), meta:{title:'领取记录',event:true} },
      { path: 'cards', component: () => import('./views/CardsView.vue'), meta:{title:'京东卡管理'} },
      { path: 'agents', component: () => import('./views/AgentsView.vue'), meta:{title:'开放平台',super:true} },
      { path: 'accounts', component: () => import('./views/AccountsView.vue'), meta:{title:'账号管理',super:true} },
      { path: 'records', redirect:'/admin/winners' }
    ]
  },
  { path: '/mail/:token?', component: () => import('./views/MailingForm.vue'),meta:{title:'邮寄地址登记'} },
  { path: '/shop/:token?', component: () => import('./views/ShopView.vue'),meta:{title:'文创橱窗'} },
  { path: '/activity/:token',component:employee,meta:{title:'活动领奖'} },
  { path: '/global-claim',component:employee,meta:{title:'跨活动领奖'} },
  { path: '/cards/:token?',component:() => import('./views/PublicCardsView.vue'),meta:{title:'京东卡领取'} },
  { path: '/ticket/:token',component:() => import('./views/ClaimTicketView.vue'),meta:{title:'领取凭证'} },
  { path: '/batch/:token',component:() => import('./views/BatchTicketView.vue'),meta:{title:'统一领取凭证'} },
  { path: '/staff/scan',component:() => import('./views/StaffScannerView.vue'),meta:staff },
  { path: '/staff/claim/:token',component:() => import('./views/StaffClaimView.vue'),meta:staff },
  { path: '/staff/batch/:token',component:() => import('./views/StaffBatchClaimView.vue'),meta:staff },
  { path: '/:fallback(.*)*',redirect:'/' }
]

const router = createRouter({ history:createWebHashHistory(import.meta.env.BASE_URL),routes,
  scrollBehavior: () => ({ top:0 }) })
router.beforeEach(to => {
  if (to.meta.auth && !signedIn()) return {path:'/login',query:{redirect:to.fullPath}}
  if (to.meta.admin && user().role==='STAFF') return '/staff/scan'
  if (to.meta.super && user().role!=='SUPER_ADMIN') return '/admin/dashboard'
})
router.afterEach(to => { document.title = [to.meta.title, '文创库存管理'].filter(Boolean).join(' · ') })
export default router
