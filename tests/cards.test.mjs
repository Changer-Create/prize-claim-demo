import assert from 'node:assert/strict'
import test from 'node:test'
import { readSheet } from 'read-excel-file/node'
import { cardTemplateBlob } from '../web/src/api/cardTemplate.js'
import { stageCounts, shanghaiInput, shanghaiIso, schedulePayload } from '../web/src/cardBatch.js'
import { readCardWorkbook } from '../supabase/functions/prize-system/cardWorkbook.mjs'

test('北京时间输入不依赖所在设备时区，空时间不转换，截止须晚于开放',()=>{
  const open='2027-01-01T00:01', close='2027-01-02T01:00'
  assert.equal(shanghaiIso(open),'2026-12-31T16:01:00.000Z')
  assert.equal(shanghaiInput(shanghaiIso(close)),close)
  assert.equal(shanghaiInput('2026-12-31T16:01:00+00:00'),open)
  assert.equal(shanghaiInput(null),'')
  assert.equal(shanghaiIso(''),null)
  assert.throws(()=>shanghaiIso('2027-02-29T12:30'),/有效/)
  assert.throws(()=>shanghaiIso('2027-01-10T24:00'),/有效/)
  const draft={name:' 模拟 ',opens:open,closes:close,revision:2}
  assert.deepEqual(schedulePayload(draft,'publish',Date.UTC(2026,1)),{
    name:'模拟',opensAt:shanghaiIso(open),closesAt:shanghaiIso(close),action:'publish',revision:2
  })
  for (const closes of [open,'2026-12-31T00:00']) assert.throws(()=>schedulePayload({...draft,closes},'save'),/晚于/)
  assert.throws(()=>schedulePayload(draft,'publish',Date.parse(shanghaiIso(close))),/已过/)
  assert.ok(schedulePayload({...draft,opens:'',closes:''},'publish'))
})

test('进度取当前所在状态，每张只计算一次，包括历史查询',()=>{
  const check=(batch,expected)=>{
    const stages=stageCounts(batch)
    assert.deepEqual(stages.map(s=>s.value),expected)
    assert.equal(stages.reduce((acc,s)=>acc+s.value,0),batch.total)
    assert.deepEqual(stages.map(s=>s.name),['未查询','已查询','已查看卡密','已确认领取'])
  }
  check({total:12,queried:9,viewed:4,confirmed:1},[3,5,3,1])
  check({total:5,queried:2,viewed:0,confirmed:0},[3,2,0,0])
  check({total:5,queried:5,viewed:5,confirmed:5},[0,0,0,5])
})

test('分配模板只有四列表头，样例数据不会被误发',async()=>{
  const blob=await cardTemplateBlob()
  assert.ok(blob.size<5242880)
  const sheet=await readSheet(Buffer.from(await blob.arrayBuffer()))
  assert.deepEqual(sheet[0],['姓名','工号','卡号','卡密'])
  assert.ok(sheet.slice(1).every(r=>r.every(v=>v==null||v==='')))
})

function grid(rows,other=false) {
  const table={'!ref':'A1:D'+rows.length}
  const key=({r,c})=>String.fromCharCode(c+65)+(r+1)
  rows.forEach((values,r)=>values.forEach((v,c)=>{
    if(v!==null)table[key({r,c})]=typeof v==='object'?v:{t:typeof v==='number'?'n':'s',v}
  }))
  const api={
    read:()=>({SheetNames:other?['名单','额外']:['名单'],Sheets:{名单:table}}),
    utils:{decode_range:()=>({e:{r:rows.length-1,c:rows[0].length-1}}),encode_cell:key}
  }
  return readCardWorkbook(api,new Uint8Array())
}

test('按表头映射原始文本，保留前导零与空行后的真实行号',()=>{
  const header=['卡密','工号','姓名','卡号'],person=['DEMO-PIN','00001','模拟员工','000123456789012345678']
  const result=grid([header,[],person])
  assert.deepEqual(result.rows,[{employeeName:'模拟员工',employeeNo:'00001',cardNumber:person[3],cardPassword:person[0],rowNumber:3}])
  assert.match(grid([header,person],true).message,/一张工作表/)
  assert.match(grid([[...header,'工号'],person]).message,/重复/)
  assert.match(grid([header.slice(0,3),person]).message,/模板/)
  assert.match(grid([header]).message,/至少/)
})
test('数值、错误和公式须更正，不回显卡密或公式内容',()=>{
  const h=['姓名','工号','卡号','卡密']
  const danger=grid([h, ['模拟甲',7,'DEMO-12345','PRIVATE'],
    ['模拟乙','001','DEMO-008',{t:'s',v:'PRIVATE',f:'OTHER'}],[],
    ['模拟丙','002',{t:'e',v:'#VALUE!'},'PRIVATE']])
  assert.equal(danger.invalid,3)
  assert.equal(danger.rows,undefined)
  assert.deepEqual(danger.errors.map(e=>e.line),[2,3,5])
  assert.doesNotMatch(JSON.stringify(danger),/PRIVATE|OTHER|#VALUE|DEMO/)
  assert.equal(grid([h,...Array.from({length:101},()=>['甲',1,'123','123'])]).errors.length,100)
})
