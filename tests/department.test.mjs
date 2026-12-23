import test from 'node:test'
import assert from 'node:assert/strict'
import {departmentLabel, departmentSheet, groupPrizes, planDepartments, selectionBody, unassigned} from '../web/src/department.js'

const row=(id,no,name,department='',status='WAITING')=>({id,employee_no:no,employee_name:name,department,status,
  claim_revision:status==='PENDING'?undefined:3})
const roster=[row(1,'001','甲'),row(1,'001','甲','','PENDING'),row(2,'002','甲','研发中心'),
  row(3,'003','丙','子公司','CLAIMED'),row(4,'004','丁','销售部'),row(5,'004','丁','销售部','CLAIMED')]
const dept=(no,who,d)=>({工号:no,姓名:who,[departmentLabel]:d})

test('部门回填以工号合并同一人的正式和待分配行，区分同名员工并保留前导零',()=>{
  assert.deepEqual(departmentSheet(roster),[['甲','001',''],['甲','002','研发中心'],['丁','004','销售部']])
  const changes=planDepartments([dept(' 001 ',' 甲 ',' 总裁办 '),dept('001','甲','总裁办'),dept('002','甲','研发中心'),dept('003','丙',' ')],roster)
  assert.equal(changes.skipped,1)
  assert.equal(changes.changed,2)
  assert.equal(changes.rows.length,1)
  assert.deepEqual(changes.rows[0].previous,[{id:1,status:'WAITING',revision:3,department:''},{id:1,status:'PENDING',revision:0,department:''}])
  assert.equal(changes.rows[0].department,'总裁办')
  assert.equal(changes.preview[0].count,2)
})
test('错误姓名、未知工号、部门冲突、占位符及已领取历史拒绝覆盖',()=>{
  for(const rows of [[dept('001','乙','甲部')],[dept('1','甲','甲部')],[dept('001','甲','甲部'),dept('001','甲','乙部')],
    [dept('001','甲','待确认')],[dept('004','丁','研发部')],[dept('002','甲','部'.repeat(121))],
    [dept('002','甲','研发\n部')]]) assert.throws(()=>planDepartments(rows,roster))
  for(const s of ['','  ','—','未匹配','待核实'])assert.ok(unassigned(s))
  assert.equal(planDepartments([dept('003','丙','子公司')],roster).changed,0)
})
test('汇总按奖品及单位累加，生成请求只带本人、活动、部门、所选行和版本',()=>{
  const lines=[{id:11,claim_revision:2,prize_name:'笔',unit:'支',quantity:2},
    {id:12,claim_revision:3,prize_name:'笔',unit:'支',quantity:4},
    {id:13,claim_revision:1,prize_name:'笔',unit:'套',quantity:1}]
  assert.deepEqual(groupPrizes(lines).map(x=>[x.name,x.unit,x.quantity]),[['笔','支',6],['笔','套',1]])
  const person={employeeName:' 甲 ',employeeNo:'001'},option={department:'甲部',activityToken:'test'}
  assert.deepEqual(selectionBody(person,option,lines.slice(1)),{receiverName:'甲',receiverEmployeeNo:'001',activityToken:'test',
    department:'甲部',recordIds:[12,13],recordRevisions:{12:3,13:1}})
  for(const rs of [[],[lines[0],lines[0]],Array(1001).fill(lines[0])]) assert.throws(()=>selectionBody(person,option,rs))
  assert.throws(()=>selectionBody(person,null,lines))
})
