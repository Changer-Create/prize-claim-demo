import test from 'node:test'
import assert from 'node:assert/strict'
import { api, NetworkError, report } from '../web/src/api/client.js'
import { reportPrizeQuery } from '../web/src/api/prizeQuery.js'

const message = '请联系现场工作人员，用备用纸质版签收'

function setup(t, fetch) {
  const alerts = [], errors = []
  const globals = {
    sessionStorage: { getItem: () => null },
    fetch,
    ElMessage: { error: text => errors.push(text) },
    ElMessageBox: { alert: async (...args) => { alerts.push(args) } }
  }
  for (const [name, value] of Object.entries(globals)) {
    const before = Object.getOwnPropertyDescriptor(globalThis, name)
    Object.defineProperty(globalThis, name, { value, configurable: true })
    t.after(() => before ? Object.defineProperty(globalThis, name, before) : delete globalThis[name])
  }
  return { alerts, errors }
}

test('查询遇断网或超时只弹一次纸质签收提示，恢复后可以重试', async t => {
  const failures = [new TypeError('Failed to fetch'), new DOMException('Timeout', 'AbortError')]
  const { alerts, errors } = setup(t, async () => {
    if (failures.length) throw failures.shift()
    return Response.json({ employeeExists: false, records: [] })
  })
  for (const path of ['/public/query','/public/global-query']) {
    await api.post(path, {}).catch(reportPrizeQuery)
    const [text, title, options] = alerts.at(-1)
    assert.equal(text, message)
    assert.equal(title, '网络连接失败')
    assert.equal(options.confirmButtonText, '我知道了')
  }
  const result = await api.post('/public/query', {}).catch(reportPrizeQuery)
  assert.equal(result.data.employeeExists, false)
  assert.equal(alerts.length, 2)
  assert.deepEqual(errors, [])
})

test('网关超时提供现场指引，活动状态、限流和非网络错误保留普通提示', async t => {
  const { alerts, errors } = setup(t, async () => responses.shift())
  const responses = [
    Response.json({}, {status: 408}), Response.json({}, {status: 504}),
    Response.json({message:'活动未开放'}, {status: 403}),
    Response.json({message:'请稍后再试'}, {status: 429}),
    new Response('<html>bad data</html>')
  ]
  for (let i=0; i<5; i++) await api.post('/public/query', {}).catch(reportPrizeQuery)
  assert.deepEqual(alerts.map(([text]) => text), [message, message])
  assert.deepEqual(errors, ['活动未开放', '请稍后再试', '服务响应异常，请刷新后重试'])
})

test('发放、签收等写入请求断网时仍提示核对状态，避免重复发放', async t => {
  const { alerts, errors } = setup(t, async () => { throw new TypeError('Failed to fetch') })
  const error = await api.post('/public/claim-batches', {}).catch(e => e)
  assert.ok(error instanceof NetworkError)
  report(error)
  assert.deepEqual(alerts, [])
  assert.deepEqual(errors, ['网络连接中断，请刷新核对记录后再操作'])
})
