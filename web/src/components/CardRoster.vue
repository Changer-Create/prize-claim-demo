<script setup>
import { computed, onBeforeUnmount, reactive, ref, shallowRef, watch } from 'vue'
import { Download, Refresh, Search } from '@element-plus/icons-vue'
import { api, report } from '../api/client.js'
import {
  assignmentBody, cardLabel, cardStatuses, cardTime, exportPendingCards,
  getCardPage, getEligibleCards, recordsPath
} from '../cardRoster.js'
import '../styles/card-roster.css'

const props = defineProps({ batch: { type: Object, required: true } })
const emit = defineEmits(['close', 'changed'])
const open = ref(true)
const roster = shallowRef(null)
const task = ref('')
const failed = ref(false)
const keyword = ref('')
const status = ref('')
const page = ref(1)
const pageSize = ref(20)
const list = ref(null)

const loading = ref(false)
const count = ref(0), total = ref(0), pageRows = shallowRef([])
const tones = { UNQUERIED: 'neutral', QUERIED: 'queried', VIEWED: 'hold', CONFIRMED: 'plus' }

function resetFilters() {
  keyword.value = ''
  status.value = ''
  page.value = 1
}
function changePage(value) {
  if (page.value === value || task.value || editing.value) return
  page.value = value
  refresh()
  list.value?.scrollIntoView({ block: 'start' })
}

const editing = ref(false)
const selected = shallowRef(null)
const sequence = ref('')
const eligible = shallowRef([])
const applyGroup = ref(false)
const editCount = computed(() => applyGroup.value ? eligible.value.length : 1)
const draft = reactive({ employeeName: '', employeeNo: '' })
const review = shallowRef(null)
const validation = ref('')

// 同一批次串行操作。换批、关闭或卸载后，旧请求不得改变新名单或弹出消息。
let generation = 0, timer, controller
function cancelRead() {
  clearTimeout(timer)
  controller?.abort()
}
function invalidate() {
  generation++
  cancelRead()
}
onBeforeUnmount(invalidate)
watch(() => props.batch.id, () => {
  invalidate()
  task.value = ''
  editing.value = false
  selected.value = null
  roster.value = null
  pageRows.value = []
  resetFilters()
  refresh()
}, { immediate: true })
watch([keyword,status,pageSize], ([word],[previous])=>{
  page.value=1
  refresh(word && word!==previous ? 280 : 0)
})

function refresh(delay=0) {
  if (!open.value || editing.value) return
  cancelRead()
  const request = new AbortController()
  controller = request
  const filters = {page:page.value,size:pageSize.value,status:status.value,keyword:keyword.value.trim()}
  loading.value = true
  failed.value = false
  async function read() {
    try {
      const data = await getCardPage(props.batch.id,filters,request.signal)
      if (request.signal.aborted) return
      roster.value = data.summary
      count.value = data.people
      total.value = data.total
      pageRows.value = data.rows
      page.value = data.page
      if (list.value) list.value.scrollTop = 0
    } catch (error) {
      if (request.signal.aborted) return
      roster.value = null
      pageRows.value = []
      failed.value = true
      report(error)
    } finally {
      if (!request.signal.aborted) loading.value = false
    }
  }
  if (delay>0) timer=setTimeout(read,delay)
  else return read()
}

async function download(unqueriedOnly) {
  if (task.value || editing.value) return
  const current = generation
  task.value = unqueriedOnly ? 'unqueried' : 'pending'
  try {
    await exportPendingCards(props.batch, {
      unqueriedOnly, isCurrent: () => current === generation, onRecords: () => refresh()
    })
  } finally {
    if (current === generation) task.value = ''
  }
}

async function edit(card, position, person) {
  if (task.value || loading.value || editing.value || card.locked !== false) return
  const current = generation
  task.value='eligible'
  try {
    const group = await getEligibleCards(props.batch.id,card)
    if (current !== generation) return
    eligible.value = group
  } catch(error) {
    if (current === generation) { report(error); await refresh() }
    return
  } finally {
    if (current === generation) task.value=''
  }
  selected.value = card
  sequence.value = person.total > 1 ? '第 ' + position + ' / ' + person.total + ' 张 · ' : ''
  applyGroup.value = false
  draft.employeeName = card.employee_name
  draft.employeeNo = card.employee_no
  validation.value = ''
  review.value = null
  editing.value = true
}

function preview() {
  if (!editing.value || task.value || review.value) return
  try {
    const body = assignmentBody(selected.value, draft)
    if (applyGroup.value) body.group = eligible.value.map(({id,revision}) => ({id,revision}))
    review.value = body
    validation.value = ''
  } catch (error) {
    validation.value = error.message
  }
}

async function save() {
  const card = selected.value
  if (!editing.value || task.value || !review.value || card.locked !== false) return
  const current = generation
  task.value = 'saving'
  try {
    await api.patch(recordsPath(props.batch.id) + '/' + card.id, review.value)
    if (current !== generation) return
    emit('changed')
    ElMessage.success('已修改 ' + editCount.value + ' 张卡的分配，新分配已恢复为未查询')
  } catch (error) {
    if (current === generation) report(error)
  } finally {
    // 版本冲突或网络中断也重新核对，不能沿用原有的未锁定状态重试。
    if (current === generation) {
      editing.value = false
      task.value = ''
      await refresh()
    }
  }
}
</script>

<template>
  <el-drawer v-model="open" title="京东卡名单管理" class="card-roster" size="100%" append-to-body
    :show-close="!editing" :close-on-click-modal="!editing" :close-on-press-escape="!editing"
    @close="invalidate" @closed="emit('close')">
    <div class="roster-head">
      <div class="roster-batch">
        <h3>{{ batch.name }}</h3>
        <p v-if="roster">
          共 <b>{{ roster.total }}</b> 张，已确认领取 <b>{{ roster.confirmed }}</b> 张，未领取 <b>{{ roster.total - roster.confirmed }}</b> 张
        </p>
      </div>
      <div class="roster-exports">
        <el-button type="primary" :icon="Download" :loading="task === 'pending'" :disabled="!!task" @click="download(false)">导出未领取名单</el-button>
        <el-button :loading="task === 'unqueried'" :disabled="!!task" @click="download(true)">导出未查询</el-button>
        <small>按整批最新名单导出，忽略筛选。未领取包含所有未确认的卡。</small>
      </div>
    </div>

    <div v-if="roster" class="roster-summary">
      <strong>共 {{ roster.people }} 人</strong>
      <span>全部确认 <b>{{ roster.complete }}</b> 人</span>
      <span>部分确认 <b>{{ roster.partial }}</b> 人</span>
      <span>均未确认 <b>{{ roster.people - roster.complete - roster.partial }}</b> 人</span>
    </div>

    <div class="roster-filters">
      <el-input v-model="keyword" :disabled="!!task" @keyup.enter="refresh()" :prefix-icon="Search" clearable placeholder="搜索姓名或工号" aria-label="搜索姓名或工号"/>
      <el-select v-model="status" :disabled="!!task" aria-label="领取状态" placeholder="全部状态">
        <el-option value="" label="全部状态"/>
        <el-option v-for="(label, value) in cardStatuses" :key="value" :value="value" :label="label"/>
      </el-select>
      <el-button :icon="Refresh" :loading="loading" :disabled="!!task" @click="refresh()">刷新</el-button>
      <button v-if="keyword || status" type="button" class="name-link" :disabled="!!task" @click="resetFilters">清空筛选</button>
    </div>

    <details class="roster-help">
      <summary>未确认也可能已锁定，查看分配规则</summary>
      <p>新卡已查询但尚未发出卡密时仍可修改。网络中断时，卡密可能已经发出，即使没有查看或确认时间也会锁定。是否可修改以服务端锁定标记为准。</p>
      <p>标有“旧卡”的记录曾在旧系统返回过卡密，迁移时只记为已查询。未确认领取不代表没有收到卡密。</p>
    </details>

    <div ref="list" class="roster-list table-wrap" v-loading="loading" :aria-busy="loading">
      <p v-if="failed" class="no-results" role="alert">名单加载失败，请点击刷新重试。</p>
      <p v-else-if="!pageRows.length && roster" class="no-results">
        {{ roster.total ? '没有符合筛选条件的卡片' : '本批次暂无分配记录' }}
      </p>
      <table v-else-if="pageRows.length" class="simple-table mobile-rows" aria-label="本批次单卡领取进度">
        <thead>
          <tr><th>姓名 / 工号</th><th>领取状态</th><th>卡号末四位</th><th>首次查询</th><th>首次查看卡密</th><th>确认领取</th><th>分配</th></tr>
        </thead>
        <tbody>
          <tr v-for="{ person, card, position } in pageRows" :key="card.id">
            <td class="roster-person">
              <b>{{ person.name }}</b><span>{{ person.no }}</span>
              <small>已确认 {{ person.confirmed }} / {{ person.total }} 张</small>
            </td>
            <td class="roster-status">
              <span :class="['chip', tones[card.status]]">{{ cardLabel(card.status) }}</span>
              <small v-if="card.legacy" class="hold">旧卡 · 曾返回卡密</small>
              <small v-else-if="card.locked && !card.viewed_at && card.status !== 'CONFIRMED'" class="hold">可能已发出卡密</small>
            </td>
            <td class="roster-suffix" data-label="卡号末四位">
              <b>{{ card.card_last4 }}</b>
              <small v-if="person.total > 1">第 {{ position }} 张</small>
            </td>
            <td data-label="首次查询">{{ cardTime(card.queried_at) }}</td>
            <td data-label="首次查看卡密">{{ cardTime(card.viewed_at) }}</td>
            <td data-label="确认领取">{{ cardTime(card.confirmed_at) }}</td>
            <td class="row-actions">
              <span v-if="card.locked">已锁定</span>
              <button v-else type="button" :disabled="!!task"
                :aria-label="'修改' + person.name + '第' + position + '张卡的分配，尾号' + card.card_last4"
                @click="edit(card, position, person)">修改分配</button>
            </td>
          </tr>
        </tbody>
      </table>
    </div>
    <template #footer>
      <div v-if="roster" class="roster-pages">
        <span aria-live="polite">{{ count }} 人 · {{ total }} 张</span>
        <el-pagination :disabled="!!task" :current-page="page" @update:current-page="changePage" v-model:page-size="pageSize" :total="total"
          :page-sizes="[20, 50, 100]" :pager-count="5" layout="sizes, prev, pager, next, jumper"/>
      </div>
    </template>
  </el-drawer>

  <el-dialog v-model="editing" append-to-body width="480px" class="roster-editor" destroy-on-close
    :title="review ? (editCount>1?'复核多卡分配':'复核单卡分配') : '修改卡片分配'" :close-on-click-modal="false"
    :show-close="task !== 'saving'" :close-on-press-escape="task !== 'saving'">
    <template v-if="selected">
      <p class="roster-target">{{ batch.name }} · {{ sequence }}尾号 <b>{{ selected.card_last4 }}</b> · {{ cardLabel(selected.status) }}</p>
      <dl class="roster-compare">
        <dt>原分配</dt><dd><b>{{ selected.employee_name }}</b> · 工号 {{ selected.employee_no }}</dd>
        <template v-if="review">
          <dt>新分配</dt><dd><b>{{ review.employeeName }}</b> · 工号 {{ review.employeeNo }}</dd>
        </template>
      </dl>
      <el-form v-if="!review" label-position="top" @submit.prevent="preview" @input="validation = ''">
        <el-form-item label="新姓名" required>
          <el-input v-model="draft.employeeName" autocomplete="off" placeholder="请输入姓名"/>
        </el-form-item>
        <el-form-item label="新工号" required>
          <el-input v-model="draft.employeeNo" autocomplete="off" placeholder="按原样填写，保留前导零"/>
        </el-form-item>
        <el-checkbox v-if="eligible.length>1" v-model="applyGroup">同时修改该员工本批次全部可修改的 {{ eligible.length }} 张卡</el-checkbox>
        <p v-if="validation" class="minus" role="alert">{{ validation }}</p>
      </el-form>
      <p v-if="editCount>1" class="hint">共 {{editCount}} 张，尾号 {{eligible.map(c=>c.card_last4).join('、')}}。修改后全部恢复为未查询，已锁定卡片不受影响。</p>
      <p v-else class="hint">只修改这张卡，其他卡不变。修改后，新分配将恢复为未查询。</p>
    </template>
    <template #footer>
      <el-button v-if="review" :disabled="task === 'saving'" @click="review = null">返回修改</el-button>
      <el-button v-else @click="editing = false">取消</el-button>
      <el-button v-if="review" type="primary" :loading="task === 'saving'" @click="save">确认修改</el-button>
      <el-button v-else type="primary" @click="preview">核对分配</el-button>
    </template>
  </el-dialog>
</template>
