import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { recognizeInventory } from '../web/src/recognizeInventory.js'
import { checkBatch, newLine, maxLines } from '../web/src/inventoryBatch.js'

export async function testInventoryBatches({owner,post,postItem,getItem,balance,race,call,staffCall,admin,event,win}){
  const path='/inventory/movements'
  const stock=async(name,opening)=>postItem({name,opening,unit:'个',for_prize:true})
  const a=await stock('批量试验杯',12), b=await stock('批量试验贴',5)
  const campaign=await event('批量出库保护预留')
  await win(campaign,{employeeName:'测试',employeeNo:'B001',prizeName:b.name,quantity:3})
  const lines=async()=>Promise.all([a,b].map(async item=>({
    itemId:item.id,quantity:2,revision:(await getItem(item)).revision,party:'测试部门',note:'演示'
  })))
  const make=(rows,kind='USE',direction='OUT')=>({rows,direction,kind,requestId:randomUUID()})
  const send=(body,status)=>post(path,body,status)
  const [first,second]=await lines()
  const start=await owner.query("select count(*) from inventory.movements")
  const bad=async(rows,kind,direction)=>send(make(rows,kind,direction),409)
  await staffCall('POST',path,make([first,second]),403)
  await call('','POST',path,make([first,second]),401)
  const access=(await owner.query(`select has_function_privilege('anon','inventory.write_movement_batch(jsonb)','execute') a,
    has_function_privilege('authenticated','inventory.write_movement_batch(jsonb)','execute') b`)).rows[0]
  assert.deepEqual(access,{a:false,b:false})
  for(const rows of [null,{},[],[first,first],[first,null],[first,{...second,itemId:999999999}],
      [first,{...second,quantity:0}],[first,{...second,quantity:1.2}],[first,{...second,quantity:'-4'}],
      [first,{...second,revision:0}],[first,{...second,revision:undefined}],[first,{...second,revision:second.revision+1}],
      [first,{...second,kind:'PURCHASE'}],[first,{...second,party:'',note:' '}],[first,{...second,party:'a'.repeat(121)}],
      [first,{...second,party:{}}],Array(1001).fill(first)])await bad(rows)
  for(const kind of ['PURCHASE','CLAIM','REVERSE','COUNT','RESERVE','RELEASE',null])await bad([first,second],kind)
  await bad([first,second],'USE','IN')
  await bad([first,second],'GIFT','BOTH')
  await send({...make([first,second]),itemId:a.id},409)
  const conflict=await bad([first,{...second,quantity:3}])
  assert.match(conflict.message,/第 2 行.*库存不足/)
  await balance(a,12,0)
  await balance(b,5,3)
  assert.deepEqual((await owner.query('select count(*) from inventory.movements')).rows,start.rows)
  const shipment=make([first,second])
  const receipt=await send(shipment)
  assert.equal(receipt.count,2)
  assert.equal(new Set(receipt.movementIds).size,2)
  const movements=await owner.query('select kind,party,note,delta from inventory.movements where id=any($1::bigint[]) order by id',[receipt.movementIds])
  assert.deepEqual(movements.rows,Array(2).fill({kind:'USE',party:'测试部门',note:'演示',delta:-2}))
  assert.deepEqual(await send(shipment),receipt)
  await send({...shipment,kind:'GIFT'},409)
  await balance(a,10,0)
  await balance(b,3,3)
  await bad([first,second],'RETURN','IN')
  const incoming=make(await lines(),'PURCHASE','IN')
  const add=()=>call(admin,'POST',path,incoming)
  const [one,two]=await Promise.all([add(),add()])
  assert.deepEqual(one,two)
  await balance(a,12,0)
  await balance(b,5,3)
  const order=await lines()
  await race(()=>send(make(order,'GIFT')),()=>send(make([...order].reverse(),'SALE')))
  await balance(a,10,0)
  await balance(b,3,3)
  const refill=await lines()
  const returns=await send(make([{...refill[0],party:'甲'},{...refill[1],party:'乙'}],'RETURN','IN'))
  assert.equal(returns.count,2)
  await balance(a,12,0)
  await balance(b,5,3)
  console.log('PASS batch permissions, rollback, reservations, direction, stale versions, idempotency and lock order')

  // Exercise the exact bodies produced by the form, with fresh versions from the RPC.
  const overview=async()=> (await call(admin,'GET','/inventory/overview')).items
  async function parsed(mode,text){
    const items=await overview()
    const draft=recognizeInventory(text,{mode,items})
    const result=checkBatch({...draft,items,mode,rows:draft.rows.map(row=>newLine(mode,row))})
    assert.equal(result.error,'')
    assert.deepEqual(result.invalid.map(l=>l.errors),[])
    return {...result.payload,requestId:randomUUID()}
  }
  const opening=await parsed('NEW','蓝色模拟水杯500ml十只放A架，模拟胸针20枚放B区')
  assert.equal((await post('/inventory/import',opening)).imported,2)
  const buy=await parsed('IN','采购蓝色模拟水杯3只，模拟胸针4枚，来源：测试供应方')
  assert.equal((await send(buy)).count,2)
  const use=await parsed('OUT','测试组领用了蓝色模拟水杯2只、模拟胸针3枚，用于展会')
  assert.equal((await send(use)).count,2)
  const current=await overview()
  const cup=current.find(i=>i.name==='模拟水杯（蓝色 500ml）')
  const pin=current.find(i=>i.name==='模拟胸针')
  assert.deepEqual([cup.on_hand,cup.location,pin.on_hand,pin.location],[11,'A架',21,'B区'])
  console.log('PASS smart text to real creation, inbound and outbound RPCs')

  const rows=Array.from({length:maxLines},(_,i)=>({name:'回归样品'+i+'号',unit:'个',opening:0}))
  assert.equal((await post('/inventory/import',{rows,requestId:randomUUID()})).imported,maxLines)
  const bulk=await parsed('IN','采购'+rows.map(r=>r.name+'1个').join('\n')+'，来源：测试工厂')
  assert.equal((await send(bulk)).count,maxLines)
  assert.equal((await overview()).filter(i=>i.name.startsWith('回归样品')&&i.on_hand===1).length,maxLines)
  console.log('PASS full '+maxLines+'-item batch and reconciliation')
}
