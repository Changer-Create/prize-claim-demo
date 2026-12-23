import test from 'node:test'
import assert from 'node:assert/strict'
import { readSheet } from 'read-excel-file/node'
import { mailingBlob } from '../web/src/api/mailingBooks.js'
import { mailRows, mailingAddress, jdShippingText, shippingHeaders, shippingRow } from '../web/src/mailing.js'

test('名单只读取三列，兼容旧表头，合并重复工号，保留不同工号的同名员工',()=>{
  const data=mailRows([
    ['员工编号','员工姓名','所属部门','收件人','手机号码','详细地址','中奖礼品'],
    ['000012','测试甲','部门甲','其他人','13800000000','原始地址','纪念品'],
    ['000012','测试甲','部门甲'],['000013','测试甲','部门乙']
  ])
  assert.deepEqual(data,{duplicates:1,rows:[
    {employeeNo:'000012',employeeName:'测试甲',department:'部门甲'},
    {employeeNo:'000013',employeeName:'测试甲',department:'部门乙'}
  ]})
  assert.deepEqual(mailRows([['姓名','工号'],['测试乙',1234]]).rows,[{employeeName:'测试乙',employeeNo:'1234',department:''}])
})
test('缺列、缺少工号或姓名、工号冲突和错误数字格式需纠正后再导入',()=>{
  const header=['姓名','工号','部门']
  for(const rows of [[[1],['甲']],[header,['甲','']],[header,['','01']],[header,['甲','01'],['乙','01']],
    [header,['甲','01','一'],['甲','01','二']],[header,['甲',1.25]],[header,[]],
    [header,...Array.from({length:1001},(_,n)=>['甲',n])]]) assert.throws(()=>mailRows(rows))
})
test('大陆手机号兼容全角、空格、+86，拒绝邮箱和不完整的地址',()=>{
  const payload={recipient:' 收件甲 ',phone:'+86 １３８-００００-００００',region:' 广东省 ',address:'示例路 1 号\n一区'}
  assert.deepEqual(mailingAddress(payload),{recipient:'收件甲',phone:'13800000000',region:'广东省',address:'示例路 1 号 一区'})
  for(const patch of [{recipient:' '},{region:' '},{address:'user@example.com'},{address:'user＠example.com'},{address:'广东省'},{phone:'12345678901'},{address:''}])
    assert.throws(()=>mailingAddress({...payload,...patch}))
})
test('京东复制列是同一行纯文本，只包含收件人、手机和地址，完整地址不重复地区',()=>{
  const data={employee_name:'员工甲',employee_no:'000011',department:'一部',recipient:'收件乙',
    phone:'13800000000',region:'广东省广州市天河区',address:'示例路1号\nA座',submitted_at:'2026-12-23T00:00:00Z'}
  const expected='收件乙 13800000000 广东省广州市天河区示例路1号 A座'
  assert.equal(shippingHeaders.at(-1),'京东下单复制')
  assert.equal(shippingRow(data).length,shippingHeaders.length)
  assert.equal(shippingRow(data).at(-1),expected)
  assert.equal(jdShippingText({...data,address:data.region+data.address}),expected)
  assert.equal(jdShippingText(data),expected)
  assert.equal(jdShippingText({...data,region:'广东省 / 广州市 / 天河区',address:data.region+data.address}),expected)
  assert.equal(jdShippingText({...data,address:'广东省 广州市 天河区 '+data.address}),expected)
  assert.equal(jdShippingText({...data,region:'广东省，广州市，天河区',address:data.address}),expected)
  assert.equal(jdShippingText({...data,address:'示例路8号 1/2层'}),'收件乙 13800000000 广东省广州市天河区示例路8号 1/2层')
  assert.equal(shippingRow(data)[1],'000011')
  assert.equal(shippingRow(data)[4],'13800000000')
})

test('重新打开实际导出的 xlsx，复制列与单条复制一致，保留前导零和纯文本',async()=>{
  const rows=[{
    employee_name:'测试甲',employee_no:'00001234',department:'=1+1',recipient:'收件乙',
    phone:'13800000000',region:'广东省 广州市 天河区',address:'广东省广州市天河区示例路1号',
    submitted_at:'2026-12-23T00:00:00Z'
  },{
    employee_name:'测试乙',employee_no:'00001111',department:'第二组',recipient:'收件丙',
    phone:'13900000000',region:'示例市示例区',address:'南街3号 2栋',
    submitted_at:'2026-12-23T01:00:00Z'
  }]
  const read=async template=>readSheet(Buffer.from(await (await mailingBlob(template,rows)).arrayBuffer()))
  const [head,...data]=await read(false)
  assert.deepEqual(head,shippingHeaders)
  assert.deepEqual(data,rows.map(shippingRow))
  assert.equal(data[0][8],'收件乙 13800000000 广东省广州市天河区示例路1号')
  const [labels,...blank]=await read(true)
  assert.deepEqual(labels,['姓名','工号','部门'])
  assert.ok(blank.flat().every(value=>!value))
})
