import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'

export async function testMailing({owner,post,get,call,staffCall,admin,pub,race}){
  const totals=async()=>(await owner.query(`select (select count(*) from inventory.movements) as movements,
    (select count(*) from award_cloud.records) as awards,(select count(*) from inventory.shop_requests) as requests,
    sum(on_hand) n,sum(reserved) held from inventory.items`)).rows[0]
  const baseline=await totals()
  const base='/inventory/mailing/'
  for(const k of ['batches','create','share','reset','open','close','list','import','shipping-list','detail','remove','return']){
    const method=k==='batches'?'GET':'POST'
    await call('',method,base+k,{},401)
    await staffCall(method,base+k,{},403)
  }
  assert.deepEqual(await get(base+'batches'),[])
  const rights=await owner.query(`select has_table_privilege('anon','inventory.mail_members','select') a,
    has_table_privilege('authenticated','inventory.mail_batches','select') b,
    has_function_privilege('anon','inventory.mail_admin(text,jsonb)','execute') c,
    has_function_privilege('authenticated','inventory.mail_public(text,jsonb)','execute') d`)
  assert.deepEqual(Object.values(rights.rows[0]),[false,false,false,false])
  await post(base+'create',{name:'   '},409)
  const batch=await post(base+'create',{name:'测试寄送'})
  await post(base+'create',{name:' 测试寄送 '},409)
  const second=await call(admin,'POST',base+'create',{name:'测试二'})
  const manage=(k,p={},status)=>post(base+k,{batchId:batch.id,...p},status)
  // The gateway intercepts URLs ending in /export for the legacy claim workbook.
  await manage('export',{},404)
  const {token,revision}=await manage('share')
  const other=await manage('share',{batchId:second.id})
  const client=(k,p={},status)=>pub('mailing/'+k,{token,...p},status)
  assert.deepEqual(await client('info'),{name:'测试寄送'})
  for(const endpoint of ['info','verify','submit'])await client(endpoint,{token:'bad'},403)
  for(const forbidden of ['list','shipping-list','share','detail','import'])await client(forbidden,{},404)
  const person={employeeNo:'000008',employeeName:'测试甲'}
  const row={...person,department:'甲部门'}
  const colleague={employeeNo:'000009',employeeName:'测试乙'}
  const data={recipient:'测试收件人',phone:'13800000000',region:'广东省广州市天河区',address:'示例路 1 号'}
  const reject=await client('verify',person,403)
  assert.deepEqual(await client('verify',{...person,employeeNo:'8'},403),reject)
  await manage('import',{rows:[]},409)
  await manage('import',{rows:[row,{...row,employeeName:'不同姓名'}]},409)
  assert.equal((await manage('list')).total,0)
  await manage('import',{rows:[{...row,employeeNo:8}]},409)
  const merged=await manage('import',{rows:[row,row,colleague]})
  assert.deepEqual(merged,{added:2,existing:1})
  assert.deepEqual(await client('verify',{...person,employeeName:'测试乙'},403),reject)
  assert.deepEqual(await client('verify',{...person,employeeNo:'000009'},403),reject)
  assert.deepEqual(await client('verify',{...person,token:other.token},403),reject)
  const initial=await client('verify',{...person,employeeName:' 测试甲 '})
  assert.deepEqual(Object.keys(initial).sort(),['permit','registered'])
  assert.equal(initial.registered,false)
  const permit=initial.permit
  const form={...person,permit,...data,requestId:randomUUID()}
  await client('submit',{...form,permit:null},403)
  await client('submit',{...form,...colleague},403)
  await client('submit',{...form,token:other.token},403)
  for(const bad of [{phone:'12345678901'},{phone:'1380000'},{recipient:'　'},{address:'x@y.z'},{address:'x＠y.z'},{address:'广东省 广州市 天河区'},{address:'  '},
    {region:' '},{address:'a'.repeat(201)},{requestId:''}])await client('submit',{...form,...bad},409)
  assert.deepEqual(await manage('shipping-list'),[])
  const saved=await Promise.all([client('submit',form),client('submit',form)])
  assert.deepEqual(saved,[{registered:true},{registered:true}])
  assert.deepEqual(await client('verify',person),{registered:true})
  await client('submit',{...form,address:'改写收件地址'},409)
  await manage('import',{rows:[row]})
  await manage('import',{rows:[{...row,department:'不同部门'}]},409)
  const roster=await manage('list',{status:'REGISTERED',keyword:'甲部门'})
  assert.deepEqual([roster.total,roster.count,roster.registered],[1,2,1])
  const clamped=await manage('list',{status:'REGISTERED',page:99})
  assert.deepEqual([clamped.page,clamped.total,clamped.items.length],[1,1,1])
  assert.equal((await manage('list',{keyword:data.phone})).total,0)
  assert.equal((await manage('list',{keyword:data.address})).total,0)
  assert.equal(roster.items[0].masked_phone,'138****0000')
  for(const field of ['recipient','address','region','phone','request_id','edit_key'])assert.ok(!(field in roster.items[0]))
  const who={memberId:roster.items[0].id,revision:roster.items[0].revision}
  const details=await manage('detail',who)
  assert.deepEqual(details,{...data,submitted_at:roster.items[0].submitted_at})
  await manage('detail',{...who,batchId:second.id},409)
  await manage('remove',who,409)
  const exported=await call(admin,'POST',base+'shipping-list',{batchId:batch.id})
  assert.equal(exported.length,1)
  assert.deepEqual(exported[0],{...details,department:row.department,employee_no:row.employeeNo,employee_name:row.employeeName})
  assert.deepEqual(await manage('shipping-list',{batchId:second.id}),[])
  const b=(await get(base+'batches')).find(i=>i.id===batch.id)
  assert.equal(b.registered,1)
  assert.equal(b.token,undefined)
  const rest=(await manage('list',{status:'WAITING'})).items[0]
  await manage('remove',{memberId:rest.id,revision:rest.revision})
  await client('verify',colleague,403)
  await manage('return',who)
  await manage('return',who,409)
  await client('submit',form,403)
  const next=await client('verify',person)
  assert.notEqual(next.permit,permit)
  assert.equal((await manage('shipping-list')).length,0)
  const closed=await manage('close',{revision})
  await manage('share',{},409)
  await client('info',{},403)
  await client('verify',person,403)
  await client('submit',{...form,permit:next.permit},403)
  await manage('open',{revision},409)
  const open=await manage('open',{revision:closed.revision})
  await client('submit',{...form,permit:next.permit},403)
  const reset=await manage('reset',{revision:open.revision})
  assert.notEqual(reset.token,token)
  await manage('reset',{revision:open.revision},409)
  for(const k of ['info','verify','submit'])await client(k,form,403)
  const fresh=await client('verify',{...person,token:reset.token})
  const again={...form,permit:fresh.permit,token:reset.token,requestId:randomUUID()}
  await race(()=>client('submit',again),()=>client('submit',{...again,requestId:randomUUID(),phone:'13900000000'}))
  assert.equal((await manage('shipping-list')).length,1)
  await manage('import',{batchId:second.id,rows:Array.from({length:1000},(_,k)=>({employeeNo:'Q'+k,employeeName:'测试'+k}))})
  assert.equal((await manage('list',{batchId:second.id,page:34})).items.length,10)
  const count=await owner.query("select count(*) n from inventory.mail_actions where batch_id=$1 and action in ('detail','shipping-list','return')",[batch.id])
  assert.ok(Number(count.rows[0].n)>=5)
  assert.deepEqual(await totals(),baseline)
  console.log('PASS mailing allowlist, no public address reads, import rollback, batch isolation, reset and returns, export, concurrent duplicate prevention')
}
