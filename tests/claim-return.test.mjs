import assert from 'node:assert/strict'
import { test } from 'node:test'
import { ticketRoute, takeClaimContext, queryRoute } from '../web/src/claimReturn.js'

const token='ab'.repeat(24),activity='/activity/'+token
const person={employeeName:'示例甲',employeeNo:'00801',department:'示例中心',records:[{id:5}]}
const batch='/batch/'+'01'.repeat(24)
const single='/ticket/'+'02'.repeat(24)

test('从跨活动入口代领时只在历史中记录选定场次，重新选择仅传递领取人并且只可使用一次',()=>{
  const route=ticketRoute(batch,person,token)
  assert.deepEqual(route,{path:batch,state:{claimOrigin:activity}})
  const context=takeClaimContext(batch)
  assert.deepEqual(context,{origin:activity,employeeName:person.employeeName,employeeNo:person.employeeNo,department:true})
  assert.equal(takeClaimContext(batch),undefined)
  assert.equal(queryRoute(context,'/global-claim'),activity)
  assert.deepEqual(takeClaimContext(activity),context)
  assert.equal(takeClaimContext(activity),undefined)
})

test('单笔、跨活动批次、错误路径、刷新重开时不会取到其它凭证或同事信息',()=>{
  for(const [path,source,origin] of [[single,{...person,activityToken:token},activity],[batch,person,'/global-claim']]){
    const route=ticketRoute(path,source)
    assert.deepEqual(route,{path,state:{claimOrigin:origin}})
    const context=takeClaimContext(path)
    assert.equal(context.department,false)
    assert.equal(queryRoute(context),origin)
    assert.equal(takeClaimContext(origin).employeeNo,person.employeeNo)
    assert.equal(queryRoute(undefined,origin),origin)
    assert.equal(takeClaimContext(origin),undefined)
  }
  ticketRoute(single,person)
  assert.equal(takeClaimContext(batch),undefined)
  assert.equal(takeClaimContext(single),undefined)
  for(const previous of [undefined,activity+'?name=other','/staff/scan','/admin','https://example.org',{},'//test']) {
    assert.equal(queryRoute(undefined,previous),'/global-claim')
    assert.equal(takeClaimContext('/global-claim'),undefined)
  }
})
