import { api, report } from './api/client.js'
import { exportBook } from './api/excel.js'

export const cardStatuses = {
  UNQUERIED: '未查询', QUERIED: '已查询', VIEWED: '已查看卡密', CONFIRMED: '已确认领取'
}

export function recordsPath(batchId) {
  if (!/^[a-zA-Z0-9_-]+$/.test(batchId ?? '')) throw new Error('批次编号无效，请刷新批次列表')
  return '/cards/batches/' + batchId + '/records'
}

const text = value => String(value ?? '').trim()

function lastFour(value) {
  const suffix = [...text(value)].slice(-4)
  return suffix.length === 4 ? suffix.join('') : '—'
}

// 只保留名单所需字段。锁定信息缺失时不开放修改。
export async function getCardRecords(batchId) {
  const { data } = await api.get(recordsPath(batchId))
  return safeCards(data)
}

function safeCards(data) {
  if (!Array.isArray(data) || data.some(row => row?.id == null || !row.status)) {
    throw new Error('名单格式异常，请刷新重试')
  }
  return data.map(row => ({
    id: row.id, revision: row.revision, locked: row.locked !== false, legacy: row.legacy === true,
    employee_name: text(row.employee_name), employee_no: text(row.employee_no),
    card_last4: lastFour(row.card_last4), status: row.status,
    queried_at: row.queried_at, viewed_at: row.viewed_at, confirmed_at: row.confirmed_at
  }))
}

export async function getCardPage(batchId, filters, signal) {
  const { data } = await api.post(recordsPath(batchId) + '/page', filters, {signal})
  const cards = safeCards(data?.items)
  if (!data.summary || !Number.isInteger(data.page) || !Number.isInteger(data.total) ||
      !Number.isInteger(data.people) || cards.length > filters.size) throw new Error('分页名单格式异常，请刷新')
  const rows = cards.map((card,i) => {
    const { position, person_total: total, person_confirmed: confirmed } = data.items[i]
    if (![position,total,confirmed].every(Number.isInteger) || position<1 || position>total ||
        confirmed<0 || confirmed>total) throw new Error('卡片进度异常，请刷新')
    return {card, position, person:{name:card.employee_name, no:card.employee_no, total, confirmed}}
  })
  return {summary:data.summary, rows, page:data.page, total:data.total, people:data.people}
}

// The status filter and page can hide other editable cards belonging to this person.
export async function getEligibleCards(batchId, card) {
  const {data}=await api.post(recordsPath(batchId)+'/eligible',{id:card.id,revision:card.revision})
  if (!Array.isArray(data) || !data.some(c=>c.id===card.id && c.revision===card.revision) ||
      !data.every(c=>Number.isSafeInteger(c.id) && Number.isInteger(c.revision)))
    throw new Error('可修改卡片已变化，请刷新名单')
  return data.map(({id,revision,card_last4})=>({id,revision,card_last4:lastFour(card_last4)}))
}

// 以整批为准统计每个人的进度。搜索、状态筛选和翻页都不改变分母。
export function groupCards(records) {
  const groups = new Map()
  let confirmed = 0
  for (const card of records) {
    const key = JSON.stringify([card.employee_name, card.employee_no])
    if (!groups.has(key)) {
      groups.set(key, { name: card.employee_name, no: card.employee_no, cards: [], confirmed: 0 })
    }
    const person = groups.get(key)
    person.cards.push(card)
    if (card.status === 'CONFIRMED') {
      person.confirmed++
      confirmed++
    }
  }
  const people = [...groups.values()]
  const complete = people.filter(p => p.confirmed === p.cards.length).length
  const partial = people.filter(p => p.confirmed > 0 && p.confirmed < p.cards.length).length
  return { people, complete, partial, total: records.length, confirmed }
}

export function filterCards(people, keyword = '', status = '') {
  const word = keyword.trim().toLowerCase()
  const rows = []
  let count = 0
  for (const person of people) {
    if (word && !person.name.toLowerCase().includes(word) && !person.no.toLowerCase().includes(word)) continue
    const before = rows.length
    person.cards.forEach((card, index) => {
      if (!status || card.status === status) rows.push({ person, card, position: index + 1 })
    })
    if (rows.length > before) count++
  }
  return { rows, count }
}

export function assignmentBody(card, draft) {
  if (card.locked !== false) throw new Error('此卡已锁定，不能修改分配')
  if (card.revision == null || !/^[a-zA-Z0-9_-]+$/.test(card.id ?? '')) {
    throw new Error('卡片信息不完整，请刷新名单')
  }
  const employeeName = text(draft.employeeName)
  const employeeNo = text(draft.employeeNo)
  if (!employeeName || [...employeeName].length > 100 || /[\x00-\x1f\x7f]/.test(employeeName)) {
    throw new Error('请填写 1 至 100 字的姓名，不能含控制符')
  }
  if (['示例员工', '示例姓名', '姓名', '员工姓名', '请填写姓名', '样例员工', '员工示例'].includes(employeeName)) {
    throw new Error('请将示例姓名替换为员工的真实姓名')
  }
  if (!/^[a-zA-Z0-9](?:[a-zA-Z0-9_-]{0,78}[a-zA-Z0-9])?$/.test(employeeNo)) {
    throw new Error('工号须为 1 至 80 位，首尾为英文字母或数字，中间可用连字符和下划线')
  }
  if (/^0+$|^\d+e[+-]?\d+$|^(?:null|undefined|none|nil|nan|n[-_]?a|unknown|tbd|infinity)$/i.test(employeeNo)) {
    throw new Error('工号不能是全零、科学计数法或占位符，请核对原始工号')
  }
  if (employeeName === card.employee_name && employeeNo === card.employee_no) {
    throw new Error('姓名和工号均未改变')
  }
  return { employeeName, employeeNo, revision: card.revision }
}

// 复用时区格式器，避免导出大批名单时每个单元格都创建一个。
const clock = new Intl.DateTimeFormat('sv-SE', {
  timeZone: 'Asia/Shanghai', dateStyle: 'short', timeStyle: 'medium'
})
export function cardTime(value) {
  if (!value) return '—'
  const time = Date.parse(value)
  return Number.isFinite(time) ? clock.format(time) : '—'
}

export function cardLabel(status) {
  return Object.hasOwn(cardStatuses, status) ? cardStatuses[status] : '状态待核对'
}

function sheetText(value) {
  const cell = text(value).replace(/[\x00-\x1f\x7f]/g, '')
  return /^[\s\u200b]*[=+@＝＋＠－-]/.test(cell) ? "'" + cell : cell
}

const headers = ['批次', '姓名', '工号', '卡号末四位', '状态', '首次查询时间', '首次查看时间', '旧卡标记', '分配已锁定']

export function pendingRows(batchName, records, unqueriedOnly = false) {
  const name = sheetText(batchName)
  const rows = []
  for (const card of records) {
    if (unqueriedOnly ? card.status !== 'UNQUERIED' : card.status === 'CONFIRMED') continue
    // 字符串在 exportBook 中按文本写入，工号、尾号都不转数字。
    rows.push([
      name, sheetText(card.employee_name), sheetText(card.employee_no),
      sheetText(lastFour(card.card_last4)), cardLabel(card.status), cardTime(card.queried_at), cardTime(card.viewed_at),
      card.legacy ? '是' : '否', card.locked ? '是' : '否'
    ])
  }
  return rows
}

const exporting = new Set()

// 父页可直接调用 exportPendingCards(batch)。抽屉用 isCurrent 忽略切换批次后的响应。
export async function exportPendingCards(batch, { unqueriedOnly = false, isCurrent = () => true, onRecords } = {}) {
  const { id, name } = batch
  const key = String(id)
  if (exporting.has(key)) {
    ElMessage.info('该批次正在导出，请稍候')
    return
  }
  exporting.add(key)
  try {
    const records = await getCardRecords(id)
    if (!isCurrent()) return
    onRecords?.(records)
    const rows = pendingRows(name, records, unqueriedOnly)
    if (!rows.length) {
      ElMessage.info(unqueriedOnly ? '本批次没有未查询的卡' : '本批次没有未领取的卡')
      return 0
    }
    const title = unqueriedOnly ? '未查询名单' : '未领取名单'
    try {
      await exportBook('京东卡-' + name + '-' + title, headers, rows)
    } catch {
      throw new Error('生成或下载名单失败，请重试')
    }
    if (isCurrent()) ElMessage.success('已导出本批次' + title + '，共 ' + rows.length + ' 张')
    return rows.length
  } catch (error) {
    if (isCurrent()) report(error)
  } finally {
    exporting.delete(key)
  }
}
