import assert from 'node:assert/strict'
import {randomUUID} from 'node:crypto'
import {readFileSync} from 'node:fs'

export async function testPrivateStock({get,post,move,putItem,postItem,getItem,balance,admin,staffCall,call,pub,event,win,winner}) {
  const other=(method,path,body={},status=200)=>call(admin,method,path,body,status)
  const overview='/inventory/overview', ledger='/inventory/ledger', movements='/inventory/movements'
  const image='data:image/webp;base64,'+readFileSync('web/public/stickers/hello.webp').toString('base64')
  const ordinary=await postItem({name:'共享物品样本',opening:4})
  const before=await other('GET',overview), visible=await other('POST',ledger)
  const ownBefore=await get(overview)
  const batch={requestId:randomUUID(),rows:[
    {name:'专属测试品（甲）',private_stock:true,opening:3,image},
    {name:'专属测试品（乙）',private_stock:true,opening:0}
  ]}
  await other('POST','/inventory/import',batch,409)
  await other('POST','/inventory/items',{...batch.rows[0],requestId:randomUUID()},409)
  await postItem({...batch.rows[0],for_prize:true},409)
  assert.deepEqual(await post('/inventory/import',batch),{imported:2})
  assert.deepEqual(await post('/inventory/import',batch),{imported:2})
  const owner=await get(overview)
  assert.equal(owner.items.length,ownBefore.items.length+2)
  const [a,b]=batch.rows.map(r=>owner.items.find(i=>i.name===r.name))
  assert.ok(a.private_owner_id && a.private_owner_id===b.private_owner_id)
  for(const item of [a,b]){
    assert.ok(!item.shop_listed&&!item.shop_enabled&&!item.for_prize&&item.active)
    const detail='/inventory/items/'+item.id
    assert.deepEqual(await other('GET',detail),await other('GET','/inventory/items/99999999'))
    assert.ok((await get(detail)).changes[0].changes.after.private_owner_id)
    await staffCall('GET',detail,{},403)
    await other('PUT',detail,{...item,private_owner_id:null,requestId:randomUUID()},409)
    await putItem(item,{private_stock:false},409)
    await putItem(item,{for_prize:true},409)
    const settings={itemId:item.id,category:'测试',enabled:true,listed:true,revision:item.revision}
    await other('POST','/inventory/shop/configure',settings,409)
    await post('/inventory/shop/configure',settings,409)
    for(const kind of ['USE','COUNT','PURCHASE']){
      const input={itemId:item.id,kind,quantity:1,revision:item.revision,note:'测试',requestId:randomUUID()}
      await other('POST',movements,input,409)
      await staffCall('POST',movements,input,403)
    }
    assert.equal((await other('POST',ledger,{itemId:item.id})).total,0)
  }
  assert.deepEqual(await other('GET',overview),before)
  assert.deepEqual(await other('POST',ledger),visible)
  assert.equal((await other('POST',ledger,{keyword:'专属测试品',size:1000})).total,0)
  const keys=[a.image_key]
  assert.equal((await post('/inventory/shop/images',{keys}))[a.image_key],image)
  assert.deepEqual(await other('POST','/inventory/shop/images',{keys}),{})
  const {token}=await get('/inventory/shop/link')
  assert.ok(!(await pub('shop/catalog',{token})).some(i=>i.id===a.id||i.id===b.id))
  assert.deepEqual(await pub('shop/images',{token,keys}),{})
  await pub('shop/apply',{token,receipt:randomUUID(),itemId:a.id,itemName:a.name,quantity:1,
    applicant:'测试人员',department:'测试部门',reason:'试验'},409)
  const rows=[ordinary,a].map(i=>({itemId:i.id,quantity:1,revision:i.revision,note:'测试'}))
  await other('POST',movements,{kind:'USE',direction:'OUT',requestId:randomUUID(),rows},409)
  await balance(ordinary,4,0)
  await balance(a,3,0)
  await balance(b,0,0)
  const edit=await putItem(a,{name:'专属测试品（改名）',note:'验证可见范围'})
  assert.equal(edit.private_owner_id,a.private_owner_id)
  await move(b.id,'PURCHASE',2)
  await move(b.id,'COUNT',1,{revision:(await getItem(b)).revision})
  const issue=await move(a.id,'USE',1)
  await other('POST',movements,{requestId:randomUUID(),kind:'REVERSE',movementId:issue.id,note:'不应成功'},409)
  await balance(a,2,0)
  await post(movements,{requestId:randomUUID(),kind:'REVERSE',movementId:issue.id,note:'恢复'})
  await balance(a,3,0)
  await balance(b,1,0)
  assert.equal((await post(ledger,{itemId:a.id})).total,3)
  assert.deepEqual(await other('GET',overview),before)
  assert.deepEqual(await other('POST',ledger),visible)
  const e=await event('分配范围测试')
  await win(e,winner(edit.name),409)
  await other('POST','/activities/'+e.id+'/records',winner(edit.name),409)
  const base='/activities/'+e.id
  await post(base+'/pending',{rows:[{employee_name:'示例甲',employee_no:'001',department:'设计部',prize_name:'候选',quantity:1}]})
  const pending=(await get(base+'/roster')).pending
  const allocation={ids:[pending[0].id],picks:[{itemId:a.id,quantity:1,revision:(await getItem(a)).revision,enablePrize:true}]}
  await other('POST',base+'/allocate',allocation,409)
  await post(base+'/allocate',allocation,409)
  assert.deepEqual((await get(base+'/roster')).pending,pending)
  await balance(a,3,0)
  const pubItem=await other('POST','/inventory/items',{name:'普通物品新增测试',opening:1,requestId:randomUUID()})
  assert.equal(pubItem.private_owner_id,null)
  assert.equal((await getItem(pubItem)).on_hand,1)
  console.log('PASS private stock: owner actions, inventory totals, trends, ledger, roles, images, batch rollback, reversal, shop and prize isolation')
}
