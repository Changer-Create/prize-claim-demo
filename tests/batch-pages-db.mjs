import assert from 'node:assert/strict'

export async function testBatchPages({owner,post,get,call,admin}){
  const check=await owner.query(`select
    has_table_privilege('anon','award_cloud.card_directory','select') a,
    has_table_privilege('authenticated','award_cloud.card_directory','select') b,
    has_function_privilege('anon','award_cloud.card_roster_page(bigint,jsonb,boolean)','execute') c,
    has_function_privilege('authenticated','award_cloud.card_admin(text,text,jsonb,bigint)','execute') d,
    not relrowsecurity e from pg_class where oid='award_cloud.card_directory'::regclass`)
  assert.deepEqual(Object.values(check.rows[0]),[false,false,false,false,false])
  const timed=async(label,job)=>{
    const start=performance.now(),result=await job()
    console.log('batch',label,Math.round(performance.now()-start)+'ms',Buffer.byteLength(JSON.stringify(result))+' bytes')
    return result
  }
  const entries=Array.from({length:10000},(_,i)=>({
    employeeNo:'QA'+String(i).padStart(5,'0'),employeeName:'分页测试'+i,department:i%2?'项目一组':'二组'
  }))
  const base='/inventory/mailing/'
  const {id:batchId}=await post(base+'create',{name:'大名单寄送回归'})
  for(let n=0;n<entries.length;n+=1000)
    await post(base+'import',{batchId,rows:entries.slice(n,n+1000)})
  const mail=params=>post(base+'list',{batchId,...params})
  const one=await timed('mail first',()=>mail({}))
  assert.deepEqual([one.page,one.items.length,one.total,one.registered],[1,30,10000,0])
  const tail=await timed('mail last',()=>mail({page:999}))
  assert.deepEqual([tail.page,tail.items.length,tail.items.at(-1).employee_no],[334,10,'QA09999'])
  const m=await timed('mail keyword',()=>mail({keyword:' qa00001 ',status:'WAITING'}))
  assert.deepEqual([m.total,m.items[0].employee_name],[1,'分页测试1'])
  assert.equal((await mail({keyword:'项目一组'})).total,5000)
  assert.equal((await mail({keyword:'%_'})).total,0)
  const cards='/cards/batches'
  const rows=entries.map((r,i)=>({...(i<25?entries[0]:r),cardNumber:'PAGES-DEMO-NO-'+i,cardPassword:'PAGES-DEMO-TEST-'+i}))
  const b=await post(cards,{name:'大批次分页验证',rows})
  const root=cards+'/'+b.id+'/records'
  const page=body=>call(admin,'POST',root+'/page',body)
  const a=await timed('card first',()=>page({}))
  assert.deepEqual([a.total,a.people,a.summary.total,a.summary.people,a.items.length],[10000,9976,10000,9976,20])
  const second=await page({page:2})
  assert.equal(second.items[0].position,21)
  assert.equal(second.items[0].person_total,25)
  assert.equal(new Set([...a.items,...second.items].map(r=>r.id)).size,40)
  const match=await timed('card search',()=>page({keyword:' qa00000 ',status:'UNQUERIED',page:100}))
  assert.deepEqual([match.total,match.people,match.page,match.items.length],[25,1,2,5])
  assert.equal((await page({keyword:'分页测试9999'})).items[0].employee_no,'QA09999')
  const last=await timed('card last',()=>page({page:500,size:100}))
  assert.deepEqual([last.items.length,last.page,last.items.at(-1).employee_no],[100,100,'QA09999'])
  const group=await post(root+'/eligible',{id:second.items[0].id,revision:second.items[0].revision})
  assert.equal(group.length,25)
  assert.deepEqual(Object.keys(group[0]).sort(),['card_last4','id','revision'])
  const all=await timed('card export',()=>get(root))
  assert.equal(all.length,10000)
  assert.deepEqual(all.slice(0,20),a.items.map(({position,person_total,person_confirmed,...r})=>r))
  assert.ok(!/PAGES-DEMO|cardPassword|employee_hash|receipt|cardNumber/.test(JSON.stringify(all)))
}
