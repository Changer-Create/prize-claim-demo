import assert from 'node:assert/strict'
import {randomUUID} from 'node:crypto'

export async function testAdjustments({owner,event,postItem,win,balance,get,post,staffCall,admin,call,race,edit,move}) {
  const access=(await owner.query(`select
    has_table_privilege('service_role','inventory.claim_adjustments','update,delete,truncate') a,
    has_table_privilege('anon','inventory.claim_adjustments','select') b,
    has_function_privilege('authenticated','inventory.adjust_claim(bigint,bigint,jsonb)','execute') c`)).rows[0]
  assert.deepEqual(Object.values(access),[false,false,false])
  const cup=await postItem({name:'纠错随行杯',opening:14,for_prize:true})
  const bag=await postItem({name:'纠错帆布袋',opening:8,for_prize:true})
  const a=await event('纸质签收补录',{allow_department_proxy:true})
  const root='/activities/'+a.id, register=root+'/claim-register', adjust=root+'/claim-adjustments'
  const list=async()=>(await get(register)).records
  const stat=async()=> (await get('/activities')).find(v=>v.id===a.id)
  const staffPost=(url,body={},status)=>staffCall('POST',url,body,status)
  const asAdmin=(body,status)=>call(admin,'POST',adjust,body,status)
  const one=(employeeName,employeeNo,prizeName,quantity=1,department='企业文化组')=>({employeeName,employeeNo,prizeName,quantity,department})
  await win(a,one('小甲','001',cup.name,2))
  await win(a,one('小甲','001',bag.name))
  await win(a,one('同名','002',cup.name))
  await win(a,one('同名','003',cup.name,1,'其他部门'))
  await post(root+'/pending',{rows:[{employee_name:'待分配',employee_no:'009',prize_name:'尚未匹配',quantity:7}]})
  const preview=root+'/import-preview'
  const input=[one('待确认','007',cup.name)]
  await staffCall('POST',preview,{rows:input},403)
  assert.deepEqual(await post(preview,{rows:input}),input)
  const audit=root+'/reconciliation'
  await call('','GET',audit,{},401)
  await staffCall('GET',audit,{},403)
  const snapshot=await call(admin,'GET',audit)
  assert.equal(snapshot.roster.pending.length,1)
  assert.equal(snapshot.items.find(i=>i.name===cup.name).held,4)
  assert.deepEqual(snapshot.issues,[])
  // A mismatch in the shared stock counter must be visible even when this event balances.
  await owner.query('update inventory.items set reserved=reserved+1 where id=$1',[cup.id])
  try {
    const broken=await get(audit)
    assert.ok(broken.issues.some(i=>i.issue.includes('共享库存总预留')))
  } finally { await owner.query('update inventory.items set reserved=reserved-1 where id=$1',[cup.id]) }
  await win(a,one('异名','001',bag.name),409)
  await post(root+'/import',{rows:[one('甲','010',cup.name),one('乙','010',bag.name)]},409)
  const paged=body=>post(root+'/roster-page',body)
  const first=await paged({size:2})
  assert.equal(first.total,5)
  assert.equal(first.rows.length,2)
  assert.equal(first.summary.people,4)
  assert.equal(first.summary.alerts,2)
  assert.equal((await post(root+'/roster-export',{employeeNo:'001'})).rows.length,2)
  assert.equal((await post(root+'/roster-export',{pendingPrize:'尚未匹配'})).rows.length,1)
  const waitingPage=await paged({view:'waiting',keyword:bag.name})
  assert.equal(waitingPage.total,1)
  assert.equal(waitingPage.rows[0].records.length,2)
  assert.equal(waitingPage.quantity,3)
  const rows=await list()
  assert.equal(rows.length,4)
  assert.ok(!JSON.stringify(rows).includes('claim_token'))
  const [x,y,z,t]=[...rows].sort((a,b)=>a.id-b.id)
  const data=(action,items,patch={})=>({action,requestId:randomUUID(),reason:'已核对纸质单',activityStatus:'ACTIVE',
    rows:items.map(({id,claim_revision:revision})=>({id,revision})),...patch})
  const lookup=async row=>(await list()).find(r=>r.id===row.id)
  const raw=async row=>(await get(root+'/records')).find(r=>r.id===row.id)
  const oldClaim='/claims/'+(await raw(x)).claim_token
  const receiver={receiverName:'小甲',receiverEmployeeNo:'001',activityToken:a.public_token}
  const publicPost=(path,data,status)=>call('','POST','/public/'+path,data,status)
  const issue=async()=>'/claim-batches/'+(await publicPost('claim-batches',receiver)).batchToken
  const oldBatch=await issue()
  const proxy={claimType:'PROXY',actualReceiver:'同名',actualReceiverNo:'002'}
  const body=data('CLAIM',[x],proxy)
  const counts=async(w,p,q,c)=>{
    const rec=await stat()
    assert.deepEqual([rec.waiting_people,rec.partial_people,rec.waiting_quantity,rec.completed_people],[w,p,q,c])
    assert.equal(rec.pending_quantity,7)
    const stats=(await get(root+'/dashboard')).stats
    assert.deepEqual([stats.waiting_people,stats.partial_people,stats.waiting_quantity],[w,p,q])
  }
  await counts(3,0,5,0)
  for(const p of [register,adjust]){
    await call('','GET',p,{},401)
    await staffCall('GET',p,{},403)
  }
  await call('','POST',adjust,body,401)
  await staffPost(adjust,body,403)
  for(const patch of [{action:'DELETE'},{reason:'   '},{reason:'\t'},{reason:'　'},{reason:'a'.repeat(301)},
      {reason:{}},{requestId:null},{rows:[]},{rows:[{id:x.id}]},{activityStatus:'ENDED'},{rows:body.rows.concat(body.rows)},
      {actualReceiverNo:'003'},{actualReceiver:'未知'},{actualReceiverNo:'001'},{claimType:'other'}]){
    await asAdmin({...body,...patch,requestId:'requestId' in patch?patch.requestId:randomUUID()},409)
  }
  await asAdmin(data('CLAIM',[x,z]),409)
  const b=await event('未开始的活动',{status:'NOT_STARTED'})
  await win(b,one('小甲','001',bag.name))
  const other=(await get('/activities/'+b.id+'/claim-register')).records[0]
  await asAdmin(data('CLAIM',[x,other]),409)
  await post('/activities/'+b.id+'/claim-adjustments',data('CLAIM',[other],{activityStatus:'NOT_STARTED'}),409)
  await balance(cup,14,4)
  assert.deepEqual(await get(adjust),[])
  const [once,twice]=await Promise.all([asAdmin(body),asAdmin(body)])
  assert.deepEqual(once,twice)
  assert.deepEqual(once,{action:'CLAIM',count:1,quantity:2})
  await asAdmin({...body,reason:'不同内容'},409)
  await asAdmin(data('CLAIM',[x]),409)
  await staffPost(oldClaim+'/confirm',{},409)
  await staffPost(oldBatch+'/confirm',{},409)
  await staffCall('GET',oldBatch,{},409)
  const claimed=await lookup(x)
  assert.deepEqual([claimed.manual_claim,claimed.can_undo,claimed.claim_type,claimed.actual_receiver_no,claimed.staff_name],
    [true,true,'PROXY','002','次级管理员'])
  assert.equal((await get(adjust)).length,1)
  await counts(3,1,3,0)
  await balance(cup,12,2)
  const manual=await paged({view:'issued',status:'MANUAL'})
  assert.equal(manual.total,1)
  assert.equal(manual.rows[0].can_undo,true)
  assert.equal(manual.rows[0].claim_revision,claimed.claim_revision)
  assert.equal((await paged({view:'issued',keyword:'002',status:'PROXY'})).total,1)
  assert.equal((await paged({view:'issued',keyword:'次级管理员',status:'SELF'})).total,0)
  assert.equal((await paged({view:'issued',keyword:'次级管理员'})).total,1)
  assert.equal((await paged({view:'waiting',status:'PART'})).total,1)
  assert.equal((await paged({view:'history',keyword:'纸质'})).rows[0].action,'CLAIM')
  const issued=await get(audit)
  assert.equal(issued.items.find(i=>i.name===cup.name).issued,2)
  assert.deepEqual(issued.issues,[])
  await asAdmin(data('UNDO',[x]),409)
  const undo=data('UNDO',[claimed])
  await race(()=>asAdmin(undo),()=>post(adjust,data('UNDO',[claimed])))
  assert.deepEqual((await get(audit)).issues,[])
  assert.equal((await get(audit)).items.find(i=>i.name===cup.name).issued,0)
  await staffCall('GET',oldClaim,{},409)
  await staffPost(oldBatch+'/confirm',{},409)
  assert.equal((await paged({view:'issued'})).total,0)
  const reversed=await paged({view:'history',status:'UNDO'})
  assert.equal(reversed.total,1)
  assert.equal(reversed.rows[0].original_staff,'次级管理员')
  assert.ok(!('receipt' in reversed.rows[0]))
  const waiting=await lookup(x)
  assert.equal(waiting.claim_revision,x.claim_revision+2)
  assert.equal(waiting.status,'WAITING')
  assert.ok(!waiting.claimed_time && !waiting.actual_receiver)
  await counts(3,0,5,0)
  await balance(cup,14,4)
  assert.deepEqual(await asAdmin(body),once) // lost response, never reapply
  await asAdmin(data('CLAIM',[x]),409)
  assert.equal((await get(root+'/claims')).length,0)
  await publicPost('claim-batches',{...receiver,recordRevisions:{[x.id]:x.claim_revision,[y.id]:y.claim_revision}},409)
  const log=(await get(adjust))[0]
  assert.deepEqual([log.action,log.actual_receiver_no,log.original_staff],['UNDO','002','次级管理员'])
  assert.ok(!JSON.stringify(log).includes('claim_token'))
  await post('/inventory/movements',{requestId:randomUUID(),kind:'REVERSE',movementId:log.movement_id,note:'禁止重复冲正'},409)

  // Original QR for a completed multi-person batch must never become valid again.
  const dept={...receiver,department:'企业文化组'}
  const batchData=await publicPost('department-batches',{...dept,recordIds:[x.id,z.id],
    recordRevisions:{[x.id]:waiting.claim_revision,[z.id]:z.claim_revision}})
  const qr='/claim-batches/'+batchData.batchToken
  await staffPost(qr+'/confirm')
  const originalOther=await lookup(z)
  const scan=await lookup(x)
  assert.equal(scan.manual_claim,false)
  await asAdmin(data('UNDO',[scan]))
  await staffPost(qr+'/confirm',{},409)
  await call('','GET','/public/batches/'+batchData.batchToken,{},409)
  assert.deepEqual(await lookup(z),originalOther)
  await balance(cup,13,3)
  const current=await lookup(x)
  const dual=await issue()
  await race(()=>asAdmin(data('CLAIM',[current,y])),()=>staffPost(dual+'/confirm'))
  await balance(cup,11,1)
  await balance(bag,7,1)
  await counts(1,0,1,2)
  const queryBody={employeeName:'小甲',employeeNo:'001',activityToken:a.public_token}
  const complete=await publicPost('query',queryBody)
  assert.ok(complete.records.every(r=>r.status==='CLAIMED'))
  assert.equal(complete.pickupOptions.length,1)
  assert.ok((await publicPost('global-query',queryBody)).pickupOptions.length>0)
  assert.equal((await publicPost('department-list',dept)).people.length,0)
  const oldSingle='/claims/'+(await raw(t)).claim_token
  await race(()=>post(adjust,data('CLAIM',[t])),()=>staffPost(oldSingle+'/confirm'))
  await counts(0,0,0,3)
  await balance(cup,10,0)
  const completed=[await lookup(x),await lookup(y)]
  await edit(a,{status:'ENDED'})
  await asAdmin(data('UNDO',completed),409)
  const ended={activityStatus:'ENDED'}
  await post(adjust,data('UNDO',completed,ended))
  await balance(cup,12,0)
  await balance(bag,8,1)
  await move(bag.id,'GIFT',7)
  const toReissue=[await lookup(x),await lookup(y)]
  const beforeEnd=(await get(adjust)).length
  const failure=await asAdmin(data('CLAIM',toReissue,ended),409)
  assert.match(failure.message,/库存不足/)
  await balance(cup,12,0)
  await balance(bag,1,1)
  assert.equal((await get(adjust)).length,beforeEnd)
  assert.equal((await lookup(x)).status,'WAITING')
  await move(bag.id,'PURCHASE',1)
  await asAdmin(data('CLAIM',toReissue,ended))
  await balance(cup,10,0)
  await balance(bag,1,1)
  await counts(0,0,0,3)
  await asAdmin(data('UNDO',[await lookup(x)],ended))
  await edit(a,{status:'ACTIVE'})
  await balance(cup,12,2)
  const newSingle='/claims/'+(await raw(x)).claim_token
  assert.notEqual(newSingle,oldClaim)
  await staffPost(newSingle+'/confirm')
  await balance(cup,10,0)
  await counts(0,0,0,3)
  const all=(await get(root+'/claims'))
  assert.equal(all.length,4)
  const bundle=await get(root+'/package')
  bundle.activity.name+=' · 存档'
  bundle.activity.status='ENDED'
  const imported=await post('/activities/package-import',{package:bundle})
  const legacy=(await get('/activities/'+imported.id+'/claim-register')).records[0]
  assert.equal(legacy.can_undo,false)
  await post('/activities/'+imported.id+'/claim-adjustments',data('UNDO',[legacy],ended),409)
  await balance(cup,10,0)
  const check=await owner.query(`select r.id from award_cloud.records r
    left join inventory.movements m on m.record_id=r.id and m.kind='CLAIM'
      and not exists(select from inventory.movements v where v.reverses=m.id)
    where r.activity_id=$1 group by r.id having count(m.id)<>case when r.status='CLAIMED' then 1 else 0 end`,[a.id])
  assert.equal(check.rowCount,0)
  console.log('PASS manual verification and undo, roles, audit, QR invalidation, concurrent check-in, ended stock and reissue')
}
