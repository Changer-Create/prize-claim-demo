import assert from 'node:assert/strict'
import {randomUUID} from 'node:crypto'
import {handler} from '../supabase/functions/inventory-agent/gateway.mjs'

export async function testAgents({pool,owner,call,admin,post,postItem,getItem,balance}){
  const endpoint='/inventory/agents'
  await call('', 'POST',endpoint,{action:'list'},401)
  await call(admin,'POST',endpoint,{action:'list'},403)
  const manage=(action,p={},code)=>post(endpoint,{action,...p},code)
  const access=await owner.query("select has_function_privilege('anon','public.inventory_agent_rpc(text,text,jsonb)','execute') or has_function_privilege('authenticated','public.inventory_agent_rpc(text,text,jsonb)','execute') as bad")
  assert.equal(access.rows[0].bad,false)
  const agent=handler(async(hash,op,data)=>(await pool.query('select public.inventory_agent_rpc($1,$2,$3) as response',[hash,op,data])).rows[0].response)
  const api=async(key,path,body={},code=200)=>{
    const response=await agent(new Request('https://example.org/functions/v1/inventory-agent/'+path,{
      method:'POST',headers:{authorization:'Bearer '+key,'content-type':'application/json'},body:JSON.stringify(body)}))
    const result=await response.json()
    assert.equal(response.status,code,path+' '+(result.message||''))
    return result
  }
  const a=await postItem({name:'智能体测试品',opening:5})
  const b=await postItem({name:'智能体私人品',opening:3,private_stock:true})
  const config={name:'只读测试',grants:['stock'],scope:'shared',maxQty:3,days:30}
  const {id,key}=await manage('create',config)
  assert.match(key,/^li_[a-f0-9]{64}$/)
  const mcp=(method,params)=>api(key,'mcp',{jsonrpc:'2.0',method,params,id:1})
  assert.equal((await mcp('initialize',{})).result.serverInfo.name,'li-inventory')
  assert.equal((await mcp('tools/list')).result.tools.length,1)
  assert.deepEqual((await api(key,'v1/stock',{itemId:b.id})).items,[])
  const out={requestId:randomUUID(),itemId:a.id,revision:a.revision,kind:'USE',quantity:2,party:'领取测试'}
  await api(key,'v1/out',out,403)
  await api(key,'v1/ledger',{},403)
  const edit={...config,id,revision:1,scope:'selected',itemIds:[a.id],grants:['stock','out','ledger','in']}
  await manage('edit',{...edit,itemIds:[]},409)
  await manage('edit',edit)
  await manage('edit',edit,409)
  assert.deepEqual((await api(key,'v1/stock')).items.map(i=>i.id),[a.id])
  await api(key,'v1/out',{...out,itemId:b.id},403)
  await api(key,'v1/out',{...out,quantity:4},409)
  await api(key,'v1/in',out,409)
  await api(key,'v1/out',{...out,kind:'COUNT'},409)
  await api(key,'v1/out',{...out,revision:null},409)
  const results=await Promise.all([api(key,'v1/out',out),api(key,'v1/out',out)])
  assert.deepEqual(results.map(r=>r.replayed).sort(),[false,true])
  assert.equal(results[0].movementId,results[1].movementId)
  await balance(a,3,0)
  await api(key,'v1/out',{...out,quantity:1},409)
  await api(key,'v1/out',{...out,requestId:randomUUID()},409)
  const fresh=await getItem(a)
  const incoming={...out,requestId:randomUUID(),revision:fresh.revision,kind:'RETURN'}
  const result=await mcp('tools/call',{name:'inventory_in',arguments:incoming})
  assert.equal(result.result.isError,false)
  await balance(a,5,0)
  const ledger=(await api(key,'v1/ledger',{limit:1})).items
  assert.equal(ledger[0].delta,2)
  assert.match(ledger[0].actor,/智能体/)
  assert.equal((await api(key,'v1/ledger',{before:ledger[0].id})).items[0].delta,-2)
  await manage('edit',{...edit,revision:2,itemIds:[b.id]})
  assert.deepEqual((await api(key,'v1/stock')).items.map(i=>i.id),[b.id])
  await api(key,'v1/out',out,403)
  const rotated=await manage('rotate',{id,revision:3,days:1})
  await api(key,'v1/stock',{},401)
  await api(rotated.key,'v1/stock')
  await manage('revoke',{id,revision:4})
  await api(rotated.key,'v1/stock',{},401)
  const log=await manage('logs',{id})
  assert(log.logs.some(l=>l.detail.replayed))
  assert(!JSON.stringify([log,await manage('list')]).includes(key))
  assert(!JSON.stringify(log).includes(rotated.key))
  await balance(b,3,0)
  console.log('PASS agent REST/MCP, grants, private scope, concurrent retries, rotation, audit and revocation')
}
