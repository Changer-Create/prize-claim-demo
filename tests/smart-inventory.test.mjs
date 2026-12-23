import test from 'node:test'
import assert from 'node:assert/strict'
import {completeName,parseWhole,recognizeInventory} from '../web/src/recognizeInventory.js'
import {newLine,checkBatch,inventoryPrompt,isBlank,maxLines} from '../web/src/inventoryBatch.js'
import {inbound,outbound} from '../web/src/domain.js'

const items=[
  ['帆布袋','个'],['冰箱贴','枚'],['保温杯（蓝色 500ml）','只'],['保温杯（粉色 500ml）','只'],
  ['文化衫（男款-黑色）（L）','件'],['文化衫（男款-黑色）（XL）','件'],
  ['杯子（1500ml）','只'],['停用物品','件',false]
].map(([name,unit,active=true],n)=>({name,unit,active,id:n+1,sku:'WC-00'+(n+1),on_hand:23,reserved:5,revision:9}))
const read=(str,mode='NEW')=>recognizeInventory(str,{mode,items})
const info=r=>[r.name,r.spec,r.quantity,r.unit,r.location]
function checked(text,mode='NEW',overrides={}){
  const {rows,kind,party,note}=read(text,mode)
  return checkBatch({mode,items,kind:kind||(mode==='IN'?'PURCHASE':'USE'),party,note,
    rows:rows.map(r=>newLine(mode,r)),...overrides})
}

test('每个灰字示例都能填出有效明细，保留所选出入库类型',()=>{
  const example=(mode,kind)=>{
    const [guide,sample]=inventoryPrompt(mode,kind).split('\n')
    assert.match(guide,/品名.*数量/)
    assert.doesNotMatch(guide,/单位|编码|库位|预警/)
    assert.match(sample,/^例如　.+/)
    return sample.slice(3)
  }
  const created=read(example('NEW')).rows
  assert.deepEqual(created.map(info),[['保温杯','蓝色',20,'','']])
  for(const [mode,kinds] of [['IN',inbound],['OUT',outbound]]){
    for(const kind of kinds){
      const text=example(mode,kind)
      const result=checked(text,mode,{kind})
      assert.equal(read(text,mode).kind??kind,kind)
      assert.equal(result.error,'')
      assert.deepEqual(result.invalid,[],text)
      assert.ok(result.lines.length>0)
    }
  }
})

test('one sentence fills several items with distinct specs, locations and units',()=>{
  const rows=read('新增蓝色保温杯500ml二十个放在A区2号柜，帆布袋大号30个放B架，冰箱贴星空款50枚放C柜').rows
  assert.deepEqual(rows.map(info),[
    ['保温杯','蓝色 500ml',20,'个','A区2号柜'],
    ['帆布袋','大号',30,'个','B架'],
    ['冰箱贴','星空款',50,'枚','C柜']
  ])
  assert.equal(completeName(rows[0]),'保温杯（蓝色 500ml）')
  assert.equal(completeName({name:'保温杯（蓝色 500ml）',spec:'蓝色500毫升'}),'保温杯（蓝色 500ml）')
})
test('structured and conversational fields produce only supported database fields',()=>{
  const entry=checked('名称：咖啡杯 规格：蓝色 500ml 数量：20 单位：个 库位：A-03 预警：5 分类：饮具 编码：mug-001 备注：备用 可作奖品：是')
  assert.deepEqual(entry.invalid,[])
  assert.deepEqual(entry.payload,{rows:[{name:'咖啡杯（蓝色 500ml）',opening:20,
    category:'饮具',note:'备用',for_prize:true}]})
  const row=read('钥匙扣，蓝色，中号，三十枚，分类文具，安全库存为10枚，放B-01，不做奖品，备注：新到货').rows[0]
  assert.deepEqual(info(row),['钥匙扣','蓝色 中号',30,'枚','B-01'])
  assert.deepEqual([row.threshold,row.category,row.for_prize,row.note],[10,'文具',false,'新到货'])
})
test('inline, multiline, shared and shorthand quantities retain all items',()=>{
  const pairs=text=>read(text).rows.map(r=>[r.name,r.quantity])
  for(const text of ['20个帆布袋和30枚冰箱贴','帆布袋20个 冰箱贴30枚','帆布袋20，冰箱贴30','1. 帆布袋×20\n2. 冰箱贴×30','帆布袋，数量20；冰箱贴，数量30']){
    assert.deepEqual(pairs(text),[['帆布袋',20],['冰箱贴',30]],text)
  }
  assert.deepEqual(read('帆布袋和钥匙扣各十个，都放 A 区').rows.map(info),[
    ['帆布袋','',10,'个','A区'],['钥匙扣','',10,'个','A区']
  ])
  assert.deepEqual(read('文化衫白色L码20件，蓝色XL码5件，都放B柜').rows.map(info),[
    ['文化衫','白色 L码',20,'件','B柜'],['文化衫','蓝色 XL码',5,'件','B柜']
  ])
})
test('numbers in dimensions, brand, shelf codes and threshold are not stock amounts',()=>{
  assert.deepEqual(read('桌布1.5米×2米 1,230张 预警50张，三只松鼠坚果礼盒41盒放A-03').rows.map(info),[
    ['桌布','1.5米×2米',1230,'张',''],['三只松鼠坚果礼盒','',41,'盒','A-03']
  ])
  assert.equal(read('笔记本A5 12本，预警3本，位置：二楼A区').rows[0].threshold,3)
  assert.equal(read('不锈钢水壶500ml').rows[0].quantity,undefined)
})
test('whole numbers only, including Chinese numbers and fullwidth digits',()=>{
  for(const [s,n] of [['十',10],['二十',20],['一百零三',103],['两千三百四十五',2345],['一万二千',12000],['０１２',12],['零',0]]){
    assert.equal(parseWhole(s),n,s)
  }
  for(const s of ['-1','1.5','一百二','三四','一万五','几个',''])assert.equal(parseWhole(s),undefined,s)
  for(const s of ['-3个纸杯','纸杯-1个','纸杯2.5个','纸杯三到五个','纸杯约十五个','纸杯3-5个','纸杯3个左右','纸杯2箱，每箱12个','纸杯20个，单位：箱','纸杯']){
    const result=checked(s)
    assert.equal(result.lines.length,1,s)
    assert.equal(result.invalid.length,1,s)
    assert.equal(result.lines[0].body.opening,undefined,s)
  }
  assert.equal(checked('空纸箱0个').invalid.length,0)
})
test('stock matching prioritizes code, exact name, size and distinct variants',()=>{
  const ids=text=>read(text,'OUT').rows.map(r=>r.itemId)
  assert.deepEqual(ids('WC-001 3个，WC-002 4枚'),[1,2])
  assert.deepEqual(ids('蓝色保温杯3只，粉色2只'),[3,4])
  assert.deepEqual(ids('文化衫L码黑色男款4件，文化衫XL码3件'),[5,6])
  assert.deepEqual(ids('杯子500ml三只；不存在的物品10个；停用物品2件'),[undefined,undefined,undefined])
  const [r]=read('保温杯3只','IN').rows
  assert.deepEqual(r.candidates,[3,4])
  assert.equal(r.itemId,undefined)
})
test('shared source, purpose and per-line recipient overrides do not mix',()=>{
  const res=checked('采购帆布袋20个，冰箱贴30枚，来源：文创供应商，备注：节庆备货','IN')
  assert.deepEqual(res.invalid,[])
  assert.deepEqual(res.payload,{direction:'IN',kind:'PURCHASE',rows:[
    {itemId:1,quantity:20,revision:9,party:'文创供应商',note:'节庆备货'},
    {itemId:2,quantity:30,revision:9,party:'文创供应商',note:'节庆备货'}
  ]})
  assert.equal(res.summary,'数量合计 50')
  const out=checked('综合管理部领了帆布袋2个、冰箱贴4枚，用于年会','OUT')
  assert.deepEqual(out.invalid,[])
  assert.deepEqual(out.lines.map(l=>l.after.available),[16,14])
  assert.ok(out.payload.rows.every(r=>r.party==='综合管理部'&&r.note==='用于年会'))
  for(const s of ['财务部领帆布袋2个，后勤组领冰箱贴3枚','帆布袋2个给财务部，冰箱贴3枚给后勤组']){
    const separate=checked(s,'OUT',{party:'默认去向'})
    assert.deepEqual(separate.invalid,[])
    assert.deepEqual(separate.payload.rows.map(r=>r.party),['财务部','后勤组'])
  }
})
test('no automatic conversion, use of reserved stock or silent duplicate merging',()=>{
  const use=(text,opts)=>checked(text,'OUT',{party:'活动组',...opts})
  const mismatch=use('帆布袋2箱')
  assert.match(mismatch.invalid[0].errors.join(),/总数/)
  const confirmed={...mismatch.lines[0].row,quantity:4}
  assert.equal(use('帆布袋2箱',{rows:[confirmed]}).invalid.length,0)
  assert.match(use('帆布袋19个').invalid[0].errors.join(),/预留/)
  assert.equal(use('帆布袋18个').lines[0].after.available,0)
  assert.match(use('帆布袋1个，WC-001 4个').invalid[0].errors.join(),/合并数量/)
  assert.match(checked('帆布袋1个','OUT').invalid[0].errors.join(),/去向/)
  assert.match(checked('蓝色保温杯500ml十只').invalid[0].errors.join(),/同名/)
  assert.match(checked('纸巾2包，纸巾3包').invalid[0].errors.join(),/重复/)
  assert.equal(checked('纸巾2包，编码：wc-001').invalid.length,0)
  assert.equal(use('帆布袋 2').invalid.length,0)
  assert.equal(use('帆布袋 2件').invalid.length,0)
  assert.ok(use('冰箱贴0枚').invalid.length)
  assert.ok(checked('纸巾100000001包').invalid.length)
  assert.match(checked('冰箱贴1枚','IN',{party:'A',items:items.map(i=>({...i,on_hand:1000000000}))}).invalid[0].errors.join(),/10 亿/)
})
test('separate flows, explicit manual inputs and batch limits',()=>{
  for(const [text,mode] of [['采购帆布袋2个，出库冰箱贴1枚','IN'],['入库帆布袋2个','OUT'],['盘点杯子2个','IN'],['核销帆布袋2个','OUT'],['报损抱枕2个','NEW'],['采购帆布袋2个，退回冰箱贴1枚','IN']]){
    assert.throws(()=>read(text,mode),/分开|入口/,text)
  }
  assert.throws(()=>read('  '),/描述/)
  assert.throws(()=>read('杯'.repeat(12001)),/12000/)
  assert.throws(()=>read('纸杯1个\n'.repeat(maxLines+1)),/1000/)
  assert.ok(isBlank(newLine('NEW'),'NEW'))
  assert.ok(!isBlank(newLine('IN',{itemId:2}),'IN'))
  assert.ok(checkBatch({mode:'NEW',rows:[],items}).error)
  assert.ok(checked('帆布袋1个','IN',{kind:'CLAIM'}).error)
})

test('common phrases, compact shelf locations and multi-pack ambiguity',()=>{
  assert.deepEqual(read('今天新到一批货，水杯 蓝色 500ml 20个 A1，贴纸 30枚 B2').rows.map(info),[
    ['水杯','蓝色 500ml',20,'个','A1'],['贴纸','',30,'枚','B2']
  ])
  assert.deepEqual(info(read('水壶 500ml，放A区，数量二十，单位：只，库存预警3').rows[0]),['水壶','500ml',20,'只','A区'])
  const shared=read('20只红色马克杯，30只黑色马克杯，预警都为5只，都是奖品，都放在A区3号柜')
  assert.ok(shared.rows.every(r=>r.threshold===5&&r.for_prize&&r.location==='A区3号柜'))
  const pack=read('杯子2箱×24个，红色贴纸20张')
  assert.equal(pack.rows.length,2)
  assert.equal(pack.rows[0].quantity,undefined)
  assert.equal(pack.rows[1].quantity,20)
})

test('建档只提交现有字段，图片与对应物品绑定，隐藏的分类或备注错误可定位',()=>{
  const form=rows=>checkBatch({mode:'NEW',items:[],rows})
  const manual=newLine('NEW',{name:'测试杯'})
  const image='data:image/webp;base64,AAAA'
  const recognized=newLine('NEW',{...read('测试礼品袋三十个放A架').rows[0],image})
  const entries=form([manual,recognized])
  assert.deepEqual(entries.invalid,[])
  assert.deepEqual(entries.payload.rows,[
    {name:'测试杯',category:'',for_prize:false,opening:0,note:''},
    {name:'测试礼品袋',category:'',for_prize:false,opening:30,note:'',image}
  ])
  assert.equal(entries.summary,'数量合计 30')
  assert.equal(isBlank(newLine('NEW',{image}),'NEW'),false)
  for(const field of [{category:'甲'.repeat(51)},{note:'字'.repeat(501)}]){
    const [bad]=form([manual,{...recognized,...field}]).invalid
    assert.equal(bad.number,2)
    assert.equal(bad.extraInvalid,true)
  }
})

test('colloquial directions and codes work with or without punctuation',()=>{
  const ids=s=>read(s,'OUT').rows.map(r=>r.itemId)
  assert.deepEqual(ids('物品编码：WC-001，数量：4，物品编码：WC-002，数量：5'),[1,2])
  assert.deepEqual(ids('物品编码：WC-001 3个，编号：WC-002 4枚'),[1,2])
  assert.deepEqual(ids('编码WC-001 冰箱贴2枚'),[undefined])
  assert.deepEqual(read('5个帆布袋给办公室、3枚冰箱贴给市场部','OUT').rows.map(r=>r.party),['办公室','市场部'])
  assert.equal(read('今天行政部领了2个帆布袋，冰箱贴4枚','OUT').party,'行政部')
  assert.equal(read('今天收到帆布袋 20个，冰箱贴 5枚，采购自文创公司','IN').party,'文创公司')
  assert.equal(read('采购帆布袋5个，冰箱贴3枚，来源 A公司','IN').party,'A公司')
  assert.equal(checked('给福利部发放帆布袋5个，冰箱贴4枚','OUT').invalid.length,0)
})
