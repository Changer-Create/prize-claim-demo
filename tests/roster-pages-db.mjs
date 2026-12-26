import assert from 'node:assert/strict'

export async function testRosterPages({get,post,call,staffCall,event,postItem,del,owner}){
  const a=await event('分页与搜索'),root='/activities/'+a.id
  const path=root+'/roster-page',download=root+'/roster-export'
  for(const url of [path,download]){
    await call('','POST',url,{},401)
    await staffCall('POST',url,{},403)
  }
  for(const bad of [{size:101},{page:0},{size:'x'},{view:'cards'},{keyword:'甲'.repeat(301)}])
    await post(path,bad,400)
  assert.equal((await post(path,{})).total,0)
  const prize=await postItem({name:'分页纪念品',opening:11000,for_prize:true})
  const rows=Array.from({length:10000},(_,i)=>({employeeNo:'Q'+String(i).padStart(5,'0'),
    employeeName:i===1?'测试%_号':'测试员工'+i,department:i%2?'研发部':'运营部',prizeName:prize.name,quantity:1}))
  await post(root+'/import',{rows})
  await post(root+'/pending',{rows:[{employee_no:'Q10000',employee_name:'待分配',department:'',prize_name:'待定',quantity:2}]})
  await owner.query('analyze award_cloud.records')
  const timed=async(label,job)=>{
    const start=performance.now(),result=await job()
    console.log('roster',label,Math.round(performance.now()-start)+'ms',Buffer.byteLength(JSON.stringify(result))+' bytes')
    return result
  }
  const first=await timed('page',()=>post(path,{}))
  assert.equal(first.total,10001)
  assert.equal(first.rows.length,30)
  assert.equal(first.summary.total,10002)
  assert.equal(first.summary.missing_people,1)
  assert.deepEqual(first.departments.sort(),['研发部','运营部'].sort())
  assert.equal(first.groups[0].records,1)
  assert.ok(!JSON.stringify(first).includes('claim_token'))
  const next=await post(path,{page:2})
  assert.equal(new Set([...first.rows,...next.rows].map(r=>r.id)).size,60)
  const tail=await timed('last',()=>post(path,{page:99999}))
  assert.equal(tail.page,334)
  assert.equal(tail.rows.length,11)
  assert.equal(tail.rows.at(-1).status,'PENDING')
  assert.equal((await post(path,{missingOnly:true})).total,1)
  const match=await timed('search',()=>post(path,{keyword:' q00001 '}))
  assert.equal(match.total,1)
  assert.equal(match.rows[0].employee_no,'Q00001')
  assert.equal((await post(path,{keyword:'%_'})).total,1)
  assert.equal((await post(path,{keyword:'测试',department:'研发部',status:'WAITING'})).total,5000)
  const waiting=await timed('waiting',()=>post(path,{view:'waiting',page:2}))
  assert.equal(waiting.total,10000)
  assert.equal(waiting.rows.length,30)
  const exported=await timed('filtered-export',()=>post(download,{keyword:'q000',page:2,department:'研发部'}))
  assert.equal(exported.rows.length,50)
  const scope=await post(download,{view:'winners',employeeNo:'Q00001'})
  assert.equal(scope.rows[0].claim_revision,1)
  assert.equal(scope.rows[0].employee_no,'Q00001')
  const original=await timed('original',()=>get(root+'/claim-register'))
  assert.equal(original.records.length,10000)
  assert.ok(JSON.stringify(first).length<JSON.stringify(original).length/100)
  await del(root)
}
