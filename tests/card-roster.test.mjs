import test from 'node:test'
import assert from 'node:assert/strict'
import { resolveObjectURL } from 'node:buffer'
import { readSheet } from 'read-excel-file/node'
import { api } from '../web/src/api/client.js'
import {
  assignmentBody, exportPendingCards, filterCards, getCardRecords, getCardPage, getEligibleCards, groupCards, pendingRows
} from '../web/src/cardRoster.js'

const batch = { id: 17, name: '模拟批次', total: 4, confirmed: 1 }
const sample = {
  employee_name: '模拟甲', employee_no: '00017', card_last4: '0012', revision: 0,
  locked: false, legacy: false, queried_at: null, viewed_at: null, confirmed_at: null
}
const records = [
  { ...sample, id: 1, status: 'UNQUERIED' },
  { ...sample, id: 2, status: 'CONFIRMED', locked: true, employee_no: 'B_02' },
  { ...sample, id: 3, status: 'QUERIED', locked: true, legacy: true, queried_at: '2026-01-01T20:30:00Z' },
  { ...sample, id: 4, status: 'VIEWED', locked: true, employee_name: '模拟乙', viewed_at: '2026-01-02T01:02:03Z' }
]

test('同名不同工号、同工号不同姓名分开统计，多卡进度始终按整批计算', () => {
  const roster = groupCards([...records, { ...records[1], id: 5, employee_no: '00017' }])
  assert.deepEqual([roster.total, roster.confirmed, roster.people.length, roster.complete, roster.partial], [5, 2, 3, 1, 1])
  const filtered = filterCards(roster.people, '  模拟甲 ', 'QUERIED')
  assert.equal(filtered.count, 1)
  assert.equal(filtered.rows.length, 1)
  const { person, card, position } = filtered.rows[0]
  assert.deepEqual([card.id, position, person.confirmed, person.cards.length], [3, 2, 1, 3])
  assert.deepEqual(filterCards(roster.people, 'b_0').rows.map(r => r.card.id), [2])
  assert.equal(filterCards(roster.people, '00017').count, 2)
  assert.deepEqual(filterCards(roster.people, '模拟乙', 'CONFIRMED'), { rows: [], count: 0 })
  assert.deepEqual(filterCards([]), { rows: [], count: 0 })
})

test('大名单按卡分页时，同一人相同尾号的卡仍各自保留身份与序号', () => {
  const many = Array.from({ length: 10001 }, (_, id) => ({ ...records[0], id }))
  const { rows, count } = filterCards(groupCards(many).people)
  assert.equal(count, 1)
  assert.equal(rows.length, many.length)
  assert.equal(rows[10000].position, 10001)
  assert.equal(rows[10000].card.id, 10000)
})

test('只按 locked 授权，缺少锁定标记或版本时不能提交，保留原 revision 和工号', () => {
  const draft = { employeeName: ' 新员工 ', employeeNo: ' 0001-A_b ', revision: 88 }
  const queried = { ...records[2], legacy: false, locked: false }
  assert.deepEqual(assignmentBody(queried, draft), { employeeName: '新员工', employeeNo: '0001-A_b', revision: 0 })
  assert.equal(assignmentBody({ ...records[3], locked: false, revision: 'v2' }, draft).revision, 'v2')
  for (const locked of [true, undefined, null, 'false']) {
    assert.throws(() => assignmentBody({ ...records[0], locked }, draft), /锁定/)
  }
  assert.throws(() => assignmentBody(records[2], draft), /锁定/)
  assert.throws(() => assignmentBody({ ...queried, revision: null }, draft), /刷新/)
  for (const employeeName of [' ', '示例员工', '姓名', '员工示例', '甲\u0000乙', '甲'.repeat(101)]) {
    assert.throws(() => assignmentBody(queried, { ...draft, employeeName }), /姓名/)
  }
  assert.throws(() => assignmentBody(queried, { employeeName: '模拟甲', employeeNo: '00017' }), /未改变/)
})

test('工号接受 1 至 80 位字母数字和内部连接符，排除全零、科学计数法与占位符', () => {
  const body = employeeNo => assignmentBody(records[0], { employeeName: '新员工', employeeNo })
  for (const no of ['7', 'A', '0012', 'A0-B_c', 'a'.repeat(80)]) assert.equal(body(no).employeeNo, no)
  for (const no of ['', '0', '000', '-a', 'b_', 'a b', '中文', '@123', 'a'.repeat(81),
    '1E4', '2.0e+8', '002e-3', 'Null', 'N/A', 'NA', 'N-A', 'n_a', 'undefined', 'NaN', 'none', 'nil', 'unknown', 'TBD', 'infinity']) {
    assert.throws(() => body(no), /工号/, no)
  }
})

test('导出采用文本白名单，防公式和超长尾号，未确认卡即使已锁定也保留', () => {
  const unsafe = {
    ...records[3], card_last4: '1234567890000012', employee_name: '\t=1+2', employee_no: ' +3',
    token: '禁止输出', card_no: '禁止输出', card_secret: '禁止输出', revision: '禁止输出'
  }
  const rows = pendingRows('@批次', [unsafe, records[1], records[2]])
  assert.deepEqual(rows, [
    ["'@批次", "'=1+2", "'+3", '0012', '已查看卡密', '—', '2026-01-02 09:02:03', '否', '是'],
    ["'@批次", '模拟甲', '00017', '0012', '已查询', '2026-01-02 04:30:00', '—', '是', '是']
  ])
  assert.equal(pendingRows('-1', [records[0]])[0][0], "'-1")
  assert.equal(pendingRows('批次', [{ ...unsafe, card_last4: '=1+2' }])[0][3], "'=1+2")
  assert.deepEqual(pendingRows(batch.name, records, true).map(row => row[4]), ['未查询'])
})

test('获取名单只读取本批次记录，移除多余字段，拒绝异常响应', async t => {
  const get = t.mock.method(api, 'get', async () => ({
    data: [{ ...records[0], locked: undefined, card_last4: '1234567890000012', token: '禁止输出' }]
  }))
  assert.deepEqual(await getCardRecords(batch.id), [{ ...records[0], locked: true }])
  assert.deepEqual(get.mock.calls[0].arguments, ['/cards/batches/17/records'])
  get.mock.mockImplementation(async () => ({ data: {} }))
  await assert.rejects(getCardRecords(batch.id), /名单格式/)
  get.mock.mockImplementation(async () => ({ data: [records[0], null] }))
  await assert.rejects(getCardRecords(batch.id), /名单格式/)
})

function messages(t) {
  const notices = { info: t.mock.fn(), success: t.mock.fn(), error: t.mock.fn() }
  globalThis.ElMessage = notices
  t.after(() => { delete globalThis.ElMessage })
  return notices
}

test('每次导出都重新 GET，使用项目 exportBook 在内存生成可读的文本工号 xlsx', async t => {
  const notices = messages(t)
  const get = t.mock.method(api, 'get', async () => ({ data: records }))
  const files = []
  t.mock.timers.enable({ apis: ['setTimeout'] })
  globalThis.document = {
    createElement: () => ({ click() { files.push({ blob: resolveObjectURL(this.href), name: this.download }) } })
  }
  t.after(() => { delete globalThis.document })
  assert.equal(await exportPendingCards(batch), 3)
  const onRecords = t.mock.fn()
  assert.equal(await exportPendingCards(batch, { unqueriedOnly: true, onRecords }), 1)
  assert.deepEqual(onRecords.mock.calls[0].arguments[0], records)
  t.mock.timers.tick(10000)
  assert.equal(get.mock.callCount(), 2)
  assert.equal(notices.success.mock.callCount(), 2)
  assert.equal(files[0].name, '京东卡-模拟批次-未领取名单.xlsx')
  const [header, ...rows] = await readSheet(Buffer.from(await files[0].blob.arrayBuffer()))
  assert.deepEqual(header, ['批次', '姓名', '工号', '卡号末四位', '状态', '首次查询时间', '首次查看时间', '旧卡标记', '分配已锁定'])
  assert.deepEqual(rows.map(row => row[4]), ['未查询', '已查询', '已查看卡密'])
  assert.deepEqual(rows[0].slice(2, 4), ['00017', '0012'])
  assert.equal((await readSheet(Buffer.from(await files[1].blob.arrayBuffer()))).length, 2)
})

test('导出防重复、忽略过期响应，空名单友好提示，失败后可再次导出', async t => {
  const notices = messages(t)
  const get = t.mock.method(api, 'get', async () => ({ data: records }))
  const onRecords = t.mock.fn()
  const stale = exportPendingCards(batch, { isCurrent: () => false, onRecords })
  await exportPendingCards(batch)
  await stale
  assert.equal(get.mock.callCount(), 1)
  assert.equal(onRecords.mock.callCount(), 0)
  assert.equal(notices.info.mock.callCount(), 1)
  assert.equal(notices.success.mock.callCount(), 0)
  assert.equal(notices.error.mock.callCount(), 0)
  get.mock.mockImplementation(async () => { throw new Error('模拟断网') })
  await exportPendingCards(batch)
  assert.deepEqual(notices.error.mock.calls[0].arguments, ['模拟断网'])
  get.mock.mockImplementation(async () => ({ data: [records[1]] }))
  assert.equal(await exportPendingCards(batch), 0)
  assert.match(notices.info.mock.calls.at(-1).arguments[0], /没有未领取/)
})

test('下载异常提供中文错误提示，不回显表格库的内部内容', async t => {
  const notices = messages(t)
  t.mock.method(api, 'get', async () => ({ data: records }))
  globalThis.document = { createElement() { throw new Error('模拟内部错误') } }
  t.after(() => { delete globalThis.document })
  await exportPendingCards(batch)
  assert.equal(notices.success.mock.callCount(), 0)
  assert.deepEqual(notices.error.mock.calls[0].arguments, ['生成或下载名单失败，请重试'])
})

test('分页仅展示安全字段，保留跨页卡序、整组确认数和文本工号', async t=>{
  const params={keyword:'00017',status:'UNQUERIED',page:2,size:20}
  const item={...records[0],position:21,person_total:25,person_confirmed:1,cardPassword:'should-not-appear',card_last4:'12340012'}
  const post=t.mock.method(api,'post',async()=>({data:{page:2,total:24,people:1,summary:{total:25},items:[item]}}))
  const controller=new AbortController()
  const {rows}=await getCardPage(batch.id,params,controller.signal)
  assert.deepEqual(post.mock.calls[0].arguments,['/cards/batches/17/records/page',params,{signal:controller.signal}])
  assert.deepEqual(rows[0].person,{name:sample.employee_name,no:'00017',total:25,confirmed:1})
  assert.equal(rows[0].position,21)
  assert.equal(rows[0].card.card_last4,'0012')
  assert.ok(!JSON.stringify(rows).includes('should-not-appear'))
  post.mock.mockImplementation(async()=>({data:{page:2,total:24,people:1,summary:{},items:[{...item,position:26}]}}))
  await assert.rejects(getCardPage(batch.id,params),/进度异常/)
})

test('按卡片和版本核对跨页可修改集合，拒绝过期结果',async t=>{
  const post=t.mock.method(api,'post',async()=>({data:[{id:1,revision:0,card_last4:'0001',ignored:'x'},{id:9,revision:2,card_last4:'0002'}]}))
  const list=await getEligibleCards(batch.id,records[0])
  assert.deepEqual(post.mock.calls[0].arguments,['/cards/batches/17/records/eligible',{id:1,revision:0}])
  assert.equal(list.length,2)
  assert.equal(list[0].ignored,undefined)
  await assert.rejects(getEligibleCards(batch.id,{id:1,revision:1}),/已变化/)
})
