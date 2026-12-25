import test from 'node:test'
import assert from 'node:assert/strict'
import { inbound, outbound, signed, deltaText, when, projectBalance, canReverse, scanPath, resolveScan, filterItems, isUnavailable, emptyOverview, kinds } from '../web/src/domain.js'

const prize = { sku:'A-01', name:'冰箱贴', category:'周边', location:'B2', for_prize:true, on_hand:9, reserved:5, available:4, active:true, threshold:4 }
const supply = { sku:'B-02', name:'收纳盒', category:'包装', for_prize:false, reserved:0, available:10, active:true, threshold:2 }
const retired = { ...supply, sku:'B-03',available:0,active:false }
const rows = [prize,supply,retired]

test('只标记在用且可用为零的物品，旧版字段不再参与查询',()=>{
  assert.deepEqual(filterItems(rows,{}), [prize,supply])
  const held={...prize,reserved:9,available:0}
  assert.deepEqual(filterItems([...rows,held],{mode:'empty'}),[held])
  assert.deepEqual(filterItems(rows,{mode:'prizes',text:' b2 '}),[])
  assert.deepEqual(filterItems(rows,{text:'b-02'}),[])
  assert.deepEqual(filterItems(rows,{mode:'regular',category:'包装',text:'收纳'}),[supply])
  assert.deepEqual(filterItems(rows,{mode:'inactive'}), [retired])
  assert.deepEqual(filterItems(rows,{mode:'reserved'}), [prize])
  assert.equal(isUnavailable(retired),false)
  assert.notEqual(emptyOverview().items,emptyOverview().items)
})
test('仅自己可见筛选保留零库存，普通共享档案兼容旧版本',()=>{
  const own={...supply,private_owner_id:42,available:0}
  const stock=[...rows,own,{...retired,private_owner_id:42}]
  assert.deepEqual(filterItems(stock,{mode:'private'}),[own])
  assert.deepEqual(filterItems(stock,{mode:'shared'}),[prize,supply])
  assert.deepEqual(filterItems(stock,{mode:'private',text:'收纳'}),[own])
  assert.deepEqual(filterItems(stock,{mode:'private',category:'周边'}),[])
})
test('出库和实盘不得侵占活动预留，预留单只展示预留变化',()=>{
  assert.deepEqual(projectBalance(prize,'IN',3), {onHand:12,available:7})
  assert.deepEqual(projectBalance(prize,'OUT',4), {onHand:5,available:0})
  assert.deepEqual(projectBalance(prize,'COUNT',3), {onHand:3,available:-2})
  assert.equal(deltaText({delta:0,reserved_delta:-3}), '预留 -3')
  assert.equal(deltaText({delta:-3,reserved_delta:-3}), '-3')
  assert.equal(signed(1024),'+1,024')
})
test('仅支持冲正未冲正、有数量变化的非活动出入库',()=>{
  for (const kind of ['COUNT','OPENING',...inbound,...outbound]) {
    assert.ok(kinds[kind])
    assert.ok(canReverse({kind,delta:3}))
    assert.ok(!canReverse({kind,delta:3,reversed_by:2}))
  }
  assert.ok(!canReverse({kind:'COUNT',delta:0}))
  for (const kind of ['CLAIM','RESERVE','RELEASE','REVERSE']) assert.ok(!canReverse({kind,delta:-1}))
})
test('扫码只导航到本站合法凭证，兼容旧领取链接、大小写和尾部参数',()=>{
  const id='1a'.repeat(24)
  for(const input of ['/ticket/'+id,'/staff/claim/'+id+'?client=github-system']) assert.equal(scanPath(input),'/staff/claim/'+id)
  for(const input of ['https://example.org/system/#/batch/'+id+'/','/staff/batch/'+id,('/BATCHES/'+id).toUpperCase()]) assert.equal(scanPath(input),'/staff/batch/'+id)
  for(const input of [id,'bad',id+'0','javascript:alert(1)','/activity/'+id,'/cards/'+id,'/claim/'+'m'.repeat(48)]) assert.equal(scanPath(input),'')
})
test('裸码由已登录核销端判别，经由二维码和带参数的链接时保留类型',async()=>{
  const code='ab12'.repeat(12)
  for(const kind of ['claim','batch']) {
    assert.equal(await resolveScan(' '+code.toUpperCase()+' ',async token=>{
      assert.equal(token,code)
      return {kind}
    }),'/staff/'+kind+'/'+code)
  }
  const noLookup=()=>assert.fail('带类型的链接或格式错误的输入不需要查裸码')
  assert.equal(await resolveScan('https://example.org/system/?v=1#/batch/'+code+'?a=2',noLookup),'/staff/batch/'+code)
  assert.equal(await resolveScan('/staff/claim/'+code,noLookup),'/staff/claim/'+code)
  for(const value of ['123',code+'0','/cards/'+code,'/activity/'+code]) assert.equal(await resolveScan(value,noLookup),'')
  await assert.rejects(resolveScan(code,async()=>({kind:'other'})),/未识别凭证/)
  await assert.rejects(resolveScan(code,async()=>{throw new Error('服务中断')}),/服务中断/)
})
test('流水使用北京时间，旧格式本地时间不做二次转换',()=>{
  assert.equal(when('2026-01-01T17:02:03Z'),'2026-01-02 01:02:03')
  assert.equal(when('2026-01-02 01:02:03'),'2026-01-02 01:02:03')
  assert.equal(when(null),'—')
})
