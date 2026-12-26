import test from 'node:test'
import assert from 'node:assert/strict'
import {checkIncoming,inspectRoster,reconcile} from '../web/src/reconciliation.js'
import {waitingPeople,waitingBook} from '../web/src/claimRoster.js'
import {sheetsFor} from '../web/src/api/reconciliationBook.js'

const row={employee_no:'001',employee_name:'甲',prize_name:'杯',department:'部门一',quantity:2,status:'WAITING'}
const taken={...row,employee_name:'乙',prize_name:'包',status:'CLAIMED'}
const pending={...row,prize_name:'笔',status:'PENDING'}
const item={name:'杯',assigned:2,claimed:0,waiting:2,held:2,issued:0,stock_total:2,stock_claimed:0,stock_waiting:2}
const snapshot={status:'ACTIVE',name:'核对',asOf:'2026-12-26T00:00:00Z',items:[item],history:[],issues:[],roster:{records:[row],pending:[pending]}}

test('已领或待分配中的异名不会把另一人标成部分已领，导出显式标注',()=>{
  for(const status of ['CLAIMED','PENDING']){
    const people=waitingPeople([row,{...taken,status}])
    assert.ok(people[0].conflict)
    assert.ok(!people[0].partial)
    assert.equal(waitingBook(people)[1][0][3],'工号冲突，待核对')
  }
})
test('检查已有名单和文件内部，保留前导零，区分提示和冲突',()=>{
  const r={employeeNo:'001',employeeName:'甲',prizeName:'包',department:'部门二',line:9}
  assert.throws(()=>checkIncoming([taken],[r]),/第 9 行工号 001/)
  assert.throws(()=>checkIncoming([],[r,{...r,employeeName:'乙',prizeName:'杯'}]),/不同姓名/)
  assert.throws(()=>checkIncoming([row],[{...r,prizeName:'杯'}]),/重复/)
  assert.equal(checkIncoming([row],[r])[0].issue.includes('部门不一致'),true)
  const check=inspectRoster([row,{...row,employee_no:'1'}])
  assert.equal(check.conflicts.size,0)
  assert.equal(check.issues.length,2)
})
test('逐物品核对，正负差异不能相互抵销，待分配不计库存，结束后预留为零',()=>{
  const result=reconcile(snapshot)
  assert.deepEqual([result.assigned,result.pending,result.counts.waiting,result.issues.length],[2,2,1,0])
  assert.equal(reconcile({...snapshot,status:'ENDED'}).issues.length,1)
  assert.equal(reconcile({...snapshot,status:'ENDED',items:[{...item,held:0}]}).issues.length,0)
  const mismatched=reconcile({...snapshot,items:[{...item,issued:1},{...item,name:'包',issued:-1}]})
  assert.equal(mismatched.issued,0)
  assert.equal(mismatched.issues.length,2)
  assert.equal(sheetsFor(snapshot,result).length,7)
  assert.equal(sheetsFor(snapshot,result)[4].data[1][2],'001')
})
