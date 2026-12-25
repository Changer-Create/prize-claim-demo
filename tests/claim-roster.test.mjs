import test from 'node:test'
import assert from 'node:assert/strict'
import {waitingPeople,waitingBook,issuedBook,adjustmentBook,quantity,matches} from '../web/src/claimRoster.js'

const row=(id,no,prize,quantity,status='WAITING')=>({id,employee_no:no,employee_name:'测试同名',
  department:'文化组',prize_name:prize,quantity,status})
test('剩余人数按场次内工号计算，多奖合并，部分已领只列剩余奖品，待分配不混入',()=>{
  const rows=[row(1,'001','杯',2),row(2,'001','包',1),row(3,'001','笔',5,'CLAIMED'),
    row(4,'002','杯',2),row(5,'003','包',1,'CLAIMED'),row(6,'004','随机',4,'PENDING')]
  const people=waitingPeople(rows)
  assert.equal(people.length,2)
  assert.equal(quantity(people),5)
  assert.deepEqual(people.map(p=>p.partial),[true,false])
  assert.deepEqual(waitingBook(people)[1],[
    ['文化组','测试同名','001','部分已领','杯 × 2、包 × 1',3],
    ['文化组','测试同名','002','全部未领','杯 × 2',2]])
  assert.equal(people.filter(p=>matches(' 包 ',p.employee_name,p.prizes)).length,1)
  assert.ok(!people.some(p=>p.conflict))
  assert.deepEqual(waitingPeople([]),[])
})
test('同工号不同姓名提示核对，表格保留前导零和核销方式',()=>{
  const x=row(1,'0001','奖品',1)
  assert.ok(waitingPeople([x,{...x,id:2,employee_name:'不同姓名'}])[0].conflict)
  const [header,[issued]]=issuedBook('活动',[{...x,manual_claim:true}])
  assert.equal(issued[header.indexOf('模式')],'后台手动核销')
  assert.equal(issued[header.indexOf('工号')],'0001')
  const [cols,[undo]]=adjustmentBook([{...x,action:'UNDO',reason:'误操作'}])
  assert.equal(undo[cols.indexOf('原因')],'误操作')
  assert.equal(undo[cols.indexOf('操作')],'撤销核销')
})
