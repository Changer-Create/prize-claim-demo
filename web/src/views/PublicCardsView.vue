<script setup>
import { computed, nextTick, onBeforeUnmount, onMounted, reactive, ref, shallowRef } from 'vue'
import { useRoute } from 'vue-router'
import { ArrowRight, CreditCard, Hide, Postcard, Refresh, Search, User, View } from '@element-plus/icons-vue'
import { api } from '../api/client.js'
import { when } from '../domain.js'

const token = useRoute().params.token || 'default'
const path = value => '/cards/public/' + value
const form = reactive({ employeeName: '', employeeNo: '' })
const info = ref(null), batches = ref([]), batch = ref(null), cards = ref([])
const querying = ref(''), notice = ref(''), confirming = ref(null)
const secret = shallowRef(null), copyTip = ref(''), results = ref(null)
const statuses = {
  UNQUERIED: '未查询', QUERIED: '已查询', VIEWED: '已查看卡密', CONFIRMED: '已确认领取'
}
const choosing = computed(() => !cards.value.length && batches.value.length > 0)
const period = computed(() => cards.value.length ? batch.value : info.value)
const identity = () => ({ employeeName: form.employeeName.trim(), employeeNo: form.employeeNo.trim() })
const pageVisible = () => !document.hidden && document.visibilityState === 'visible'
const visible = () => !suspended && pageVisible()
let session = 0, revealId = 0, suspended = false, deadline, frame

function time(value) {
  return when(value).replace(/:00$/, '')
}
function statusTime(card) {
  if (card.status === 'CONFIRMED') return card.confirmedAt
  if (card.status === 'VIEWED') return card.viewedAt
  if (card.status === 'QUERIED') return card.queriedAt
}
function windowMessage(item) {
  if (!item) return ''
  const now = Date.now()
  if (item.closesAt && !(now < Date.parse(item.closesAt))) return '本批次已截止，暂时无法领取。'
  if (item.opensAt && !(now >= Date.parse(item.opensAt))) return '本批次尚未开放，请在开放后刷新。'
  return ''
}
function hide() {
  ++revealId
  cancelAnimationFrame(frame)
  secret.value = null
  copyTip.value = ''
}

// api 的超时由公共客户端管理。退出查询时，作废所有旧响应和待绘制的回执。
function clearData() {
  ++session
  clearTimeout(deadline)
  hide()
  confirming.value = null
  form.employeeName = form.employeeNo = ''
  querying.value = notice.value = ''
  cards.value = []
  batches.value = []
  batch.value = null
}
function unavailable(message, item = batch.value || info.value) {
  clearData()
  info.value = { name: item?.name, opensAt: item?.opensAt, closesAt: item?.closesAt, ready: false, message }
}
function active(version = session) {
  if (version !== session || !visible() || !info.value?.ready) return false
  const message = windowMessage(info.value) || windowMessage(batch.value)
  if (message) unavailable(message)
  return !message
}
function scheduleDeadline() {
  clearTimeout(deadline)
  if (!active()) return
  if (!batch.value && batches.value.length) {
    batches.value = batches.value.filter(item => !windowMessage(item))
    if (!batches.value.length) return unavailable('可领取的批次均已截止，请刷新后重新查询。')
  }
  const windows = [info.value, ...(batch.value ? [batch.value] : batches.value)]
  const end = Math.min(...windows.filter(item => item.closesAt).map(item => Date.parse(item.closesAt)))
  if (Number.isFinite(end)) deadline = setTimeout(scheduleDeadline, Math.min(end - Date.now(), 2147483647))
}
async function refresh(message = '') {
  clearData()
  info.value = null
  notice.value = message
  const version = session
  try {
    const { data } = await api.get(path(token))
    if (version !== session || !visible()) return
    info.value = { ...data, token }
    if (!data?.ready) return unavailable(data?.message || windowMessage(data) || '暂无开放的领取入口，请稍后刷新。')
    scheduleDeadline()
  } catch {
    if (version === session && visible()) unavailable('暂时无法打开领取入口，请检查网络或领取链接。')
  }
}
function suspend() {
  suspended = true
  clearData()
  info.value = null
}
function resume() {
  if (!suspended || !pageVisible()) return
  suspended = false
  refresh('为保护你的信息，离开页面后需重新查询。')
}
function onVisibility() {
  if (pageVisible()) resume()
  else suspend()
}
onMounted(() => {
  document.addEventListener('visibilitychange', onVisibility)
  window.addEventListener('pagehide', suspend)
  window.addEventListener('pageshow', resume)
  if (visible()) refresh()
  else suspend()
})
onBeforeUnmount(() => {
  document.removeEventListener('visibilitychange', onVisibility)
  window.removeEventListener('pagehide', suspend)
  window.removeEventListener('pageshow', resume)
  suspend()
})

// 始终只接收卡片摘要，完整卡号和卡密仅属于一次展开。
function summary({ id, cardLast4, status, queriedAt, viewedAt, confirmedAt }) {
  if (id == null || !Object.hasOwn(statuses, status)) throw new Error()
  return { id, cardLast4: String(cardLast4 ?? '').slice(-4), status, queriedAt, viewedAt, confirmedAt }
}
function handleUnavailable(error) {
  const message = error.response?.data?.message || ''
  if (/回执/.test(message)) return false
  if (error.response?.status !== 410 && !/已截止|已结束|暂停|未开放|未开始|入口不可用|批次已过期/.test(message)) return false
  unavailable(message || '领取入口已关闭，请刷新后重试。')
  return true
}

async function query(choice) {
  if (querying.value || !active()) return
  if (choice && !batches.value.includes(choice)) return
  const person = identity()
  const version = ++session
  hide()
  cards.value = []
  batch.value = confirming.value = null
  if (!choice) batches.value = []
  notice.value = ''
  if (!person.employeeName || !person.employeeNo) {
    notice.value = '请填写姓名和工号。'
    return
  }

  const queryBatch = value => {
    querying.value = value
    return api.post(path(value) + '/query', { ...person, flow: 2 })
  }
  try {
    if (token === 'default' && !choice) {
      const { data } = await queryBatch('default')
      if (!active(version)) return
      const options = data.batches.filter(item => item.token && item.token !== 'default' && !windowMessage(item))
      if (!options.length) {
        if (data.batches.length) return unavailable('暂无开放的领取批次，请刷新后重新查询。')
        notice.value = '未查到可领取的批次，请核对姓名和工号。'
        return
      }
      if (options.length > 1) {
        batches.value = options
        return
      }
      choice = options[0]
    }
    batch.value = choice || info.value
    scheduleDeadline()
    if (!active(version)) return
    const { data } = await queryBatch(batch.value.token)
    if (!active(version)) return
    batch.value = { ...batch.value, name: data.name || batch.value.name, opensAt: data.opensAt, closesAt: data.closesAt }
    if (!active(version)) return
    cards.value = data.cards.map(summary)
    if (!cards.value.length) notice.value = '本批次没有查到京东卡，请核对姓名和工号。'
  } catch (error) {
    if (!active(version) || handleUnavailable(error)) return
    notice.value = error.response?.data?.message || '查询失败，请检查网络后重试。'
  } finally {
    if (version === session) {
      querying.value = ''
      if (!cards.value.length) batch.value = null
      scheduleDeadline()
    }
  }
}

function showConfirmation(card) {
  if (!active() || !cards.value.includes(card) || card.pending || card.status !== 'VIEWED') return
  hide()
  confirming.value = card
}

async function updateCard(card, action, receipt) {
  if (!active() || !cards.value.includes(card) || card.pending) return
  const isView = action === 'viewed'
  if (isView) {
    if (!receipt) return
  } else {
    if (card !== confirming.value || card.status !== 'VIEWED') return
    confirming.value = null
  }
  const version = session
  card.pending = action
  card.error = ''
  card.retryReceipt = null
  try {
    const base = path(batch.value.token)
    const body = { ...identity(), cardId: card.id }
    const { data } = isView
      ? await api.post(base + '/viewed', { ...body, receipt })
      : await api.post(base + '/confirm', body)
    if (!active(version)) return
    const next = summary(data)
    if (next.id !== card.id || (next.status !== 'CONFIRMED' && !(isView && next.status === 'VIEWED'))) throw new Error()
    // 已确认的卡仍可查看，回执不能把它改回已查看。
    if (card.status !== 'CONFIRMED' || next.status === 'CONFIRMED') Object.assign(card, next)
  } catch (error) {
    if (!active(version) || handleUnavailable(error)) return
    if (isView) card.retryReceipt = receipt
    card.error = isView ? '查看记录未同步，请重试或重新查看卡密。' : '未能核实领取结果，请重试或重新查询。'
  } finally {
    if (version === session) card.pending = ''
  }
}

// 两次动画帧之间留出一次绘制机会，每一步都核对同一次展开及实际显示的卡片。
async function recordWhenShown(card, receipt, attempt) {
  await nextTick()
  if (attempt !== revealId || !active()) return
  const panel = results.value?.querySelector('[data-secret]')
  function rendered(selector, value) {
    const node = panel.querySelector(selector)
    return node?.textContent === value && node.getClientRects().length
      && node.checkVisibility?.({ checkOpacity: true, checkVisibilityCSS: true }) !== false
  }
  function shown() {
    if (attempt !== revealId || !active() || secret.value?.id !== card.id) return false
    if (panel?.isConnected && panel.dataset.secret === String(card.id)
      && rendered('[data-number]', secret.value.cardNumber)
      && rendered('[data-password]', secret.value.cardPassword)) return true
    hide()
    card.error = '卡密未能显示，请重新查看。'
    return false
  }
  if (!shown()) return
  panel.scrollIntoView({ block: 'nearest' })
  frame = requestAnimationFrame(() => {
    if (!shown()) return
    frame = requestAnimationFrame(() => {
      if (shown()) updateCard(card, 'viewed', receipt)
    })
  })
}

async function reveal(card) {
  if (!active() || !cards.value.includes(card) || card.pending || confirming.value) return
  hide()
  const attempt = revealId, version = session
  card.pending = 'reveal'
  card.error = ''
  card.retryReceipt = null
  try {
    const { data } = await api.post(path(batch.value.token) + '/reveal', { ...identity(), cardId: card.id })
    if (!active(version) || attempt !== revealId) return
    const { cardNumber, cardPassword, receipt } = data
    if (!cardNumber || !cardPassword || !receipt) throw new Error()
    secret.value = { id: card.id, cardNumber: String(cardNumber), cardPassword: String(cardPassword) }
    recordWhenShown(card, receipt, attempt)
  } catch (error) {
    if (!active(version) || attempt !== revealId || handleUnavailable(error)) return
    card.error = '无法查看卡密，请稍后重试。'
  } finally {
    if (version === session) card.pending = ''
  }
}

async function copy(card, field) {
  if (!active() || !cards.value.includes(card) || secret.value?.id !== card.id) return
  const attempt = revealId
  try {
    await navigator.clipboard.writeText(secret.value[field])
    if (attempt === revealId && active()) copyTip.value = (field === 'cardNumber' ? '卡号' : '卡密') + '已复制，请妥善保管。'
  } catch {
    if (attempt === revealId && active()) copyTip.value = '复制失败，请长按或选中文字手动复制。'
  }
}
</script>

<template>
  <div class="mobile-flow public-cards">
    <header class="public-header">
      <router-link class="public-brand" to="/"><CreditCard/>京东卡领取</router-link>
      <router-link to="/">返回首页</router-link>
    </header>
    <main class="query-main">
      <div v-if="!info" class="query-intro" role="status">
        <img class="mascot" src="/stickers/hello.webp" alt="" width="104" height="104"/>
        <p>正在获取领取信息…</p>
      </div>
      <template v-else>
        <div class="query-intro" :class="{ compact: choosing || cards.length }">
          <img v-if="cards.length" class="mascot" src="/stickers/done.webp" alt="" width="76" height="76"/>
          <img v-else-if="choosing || !info.ready" class="mascot" src="/stickers/check.webp" alt="" width="88" height="88"/>
          <img v-else class="mascot" src="/stickers/hello.webp" alt="挥手的立小麒" width="104" height="104"/>
          <div>
            <h1>{{ choosing ? '选择领取批次' : period.name || '京东卡领取' }}</h1>
            <p v-if="!info.ready" role="alert">{{ info.message }}</p>
            <p v-else-if="choosing">共 {{ batches.length }} 个可领取批次，时间均为北京时间</p>
            <p v-else-if="cards.length">共 {{ cards.length }} 张，确认领取不代表消费。</p>
            <p v-else>{{ token === 'default' ? '输入姓名和工号，查询可领取的批次' : '输入姓名和工号，查询本批次的京东卡' }}</p>
          </div>
        </div>

        <div v-if="!choosing && (period.opensAt || period.closesAt)" class="window">
          <span v-if="period.opensAt">开放 {{ time(period.opensAt) }}</span>
          <span v-if="period.closesAt">截止 {{ time(period.closesAt) }}</span>
          <small>北京时间</small>
        </div>
        <el-button v-if="!info.ready" type="primary" class="full-action" :icon="Refresh" @click="refresh()">刷新入口</el-button>

        <form v-else-if="!choosing && !cards.length" class="query-form" autocomplete="off" @submit.prevent="query()">
          <label for="card-user">姓名</label>
          <el-input id="card-user" v-model="form.employeeName" :disabled="!!querying" :prefix-icon="User"
            size="large" autocomplete="off" placeholder="请输入姓名" maxlength="100" @input="notice = ''"/>
          <label for="card-no">工号</label>
          <el-input id="card-no" v-model="form.employeeNo" :disabled="!!querying" :prefix-icon="Postcard"
            size="large" autocomplete="off" placeholder="请输入工号" maxlength="80" @input="notice = ''"/>
          <p v-if="notice" class="feedback" role="status">{{ notice }}</p>
          <el-button native-type="submit" type="primary" :icon="Search" :loading="!!querying" size="large">查询我的京东卡</el-button>
          <small>查看卡密后，请逐张确认领取。</small>
        </form>

        <section v-else-if="choosing" class="panel batch-list" aria-label="可领取批次">
          <button v-for="item in batches" :key="item.token" type="button" :disabled="!!querying" @click="query(item)">
            <span class="card-icon"><CreditCard/></span>
            <span>
              <strong>{{ item.name }}</strong>
              <small v-if="item.opensAt">开放 {{ time(item.opensAt) }}</small>
              <small v-if="item.closesAt">截止 {{ time(item.closesAt) }}</small>
            </span>
            <span v-if="querying === item.token" role="status">查询中…</span>
            <ArrowRight v-else/>
          </button>
          <p v-if="notice" class="feedback" role="alert">{{ notice }}</p>
        </section>

        <section v-else ref="results" aria-label="我的京东卡">
          <div class="list-tools">
            <span>查看卡密时，请注意周围环境。</span>
            <el-button v-if="batches.length > 1" link type="primary"
              @click="refresh('切换批次前，请重新输入姓名和工号。')">切换批次</el-button>
          </div>
          <article v-for="(card, index) in cards" :key="card.id" class="panel jd-card">
            <div class="card-heading">
              <span class="card-icon"><CreditCard/></span>
              <div>
                <h2>京东卡 {{ index + 1 }}</h2>
                <p>尾号 <b>{{ card.cardLast4 }}</b></p>
              </div>
              <div class="card-state">
                <span class="chip" :class="card.status">{{ statuses[card.status] }}</span>
                <time v-if="statusTime(card)" :datetime="statusTime(card)" title="北京时间">
                  {{ time(statusTime(card)) }}
                </time>
              </div>
            </div>
            <div v-if="secret?.id === card.id" class="secret" :data-secret="card.id">
              <div class="secret-row">
                <span>卡号</span><code data-number>{{ secret.cardNumber }}</code>
                <el-button link type="primary" @click="copy(card, 'cardNumber')">复制卡号</el-button>
              </div>
              <div class="secret-row">
                <span>卡密</span><code data-password>{{ secret.cardPassword }}</code>
                <el-button link type="primary" @click="copy(card, 'cardPassword')">复制卡密</el-button>
              </div>
              <p v-if="copyTip" role="status">{{ copyTip }}</p>
            </div>
            <div v-if="card.pending === 'viewed'" class="feedback" role="status">正在同步查看记录…</div>
            <div v-else-if="card.error" class="feedback" role="alert">
              {{ card.error }}
              <el-button v-if="card.retryReceipt" link type="primary" :disabled="!!card.pending"
                @click="updateCard(card, 'viewed', card.retryReceipt)">重试回执</el-button>
            </div>
            <div class="card-actions">
              <el-button v-if="secret?.id === card.id" :icon="Hide" size="large" @click="hide">隐藏卡密</el-button>
              <el-button v-else :icon="View" size="large" type="primary" :plain="card.status === 'VIEWED' || card.status === 'CONFIRMED'"
                :loading="card.pending === 'reveal'" :disabled="!!card.pending" @click="reveal(card)">查看卡密</el-button>
              <el-button v-if="card.status === 'VIEWED'" type="primary" size="large" :disabled="!!card.pending"
                :loading="card.pending === 'confirm'" @click="showConfirmation(card)">确认领取</el-button>
            </div>
          </article>
        </section>
        <el-button v-if="choosing || cards.length || querying" class="full-action" size="large" @click="refresh()">清除并返回</el-button>
      </template>

      <el-dialog v-if="confirming" :model-value="true" title="确认领取这张京东卡？" width="400px"
        :close-on-click-modal="false" @close="confirming = null">
        <p>请确认已收到尾号为 <b>{{ confirming.cardLast4 }}</b> 的京东卡。</p>
        <p class="confirm-note">确认仅记录领取，不代表消费。确认后仍可查看卡密。</p>
        <template #footer>
          <el-button @click="confirming = null">取消</el-button>
          <el-button type="primary" @click="updateCard(confirming, 'confirm')">确认已领取</el-button>
        </template>
      </el-dialog>
    </main>
  </div>
</template>

<style scoped src="../styles/public-cards.css"></style>
