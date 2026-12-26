import assert from 'node:assert/strict'

// Exercise the migration against an open V2 batch. The old query always returned secrets.
export async function seedOldCards(owner) {
  await owner.query("insert into award_cloud.card_batches(name) values('历史批次')",[])
  await owner.query(`insert into award_cloud.cards(batch_id,employee_hash,card_hash,card_data,first_viewed_at)
    select b.id,encode(extensions.hmac(convert_to(jsonb_build_array('旧同事'||n,'00'||n)::text,'UTF8'),decode(s.value,'hex'),'sha256'),'hex'),
      encode(extensions.hmac(convert_to('SAMPLE-000'||n,'UTF8'),decode(s.value,'hex'),'sha256'),'hex'),
      extensions.pgp_sym_encrypt(jsonb_build_object('employeeName','旧同事'||n,'employeeNo','00'||n,
        'cardNumber','SAMPLE-000'||n,'cardPassword','OLD-DEMO-PIN-'||n)::text,s.value,'cipher-algo=aes256'),
      case when n=1 then now()-interval '3 days' end
    from award_cloud.card_batches b cross join generate_series(1,2) n cross join award_cloud.settings s
    where s.name='card_key' and b.name='历史批次'`)
}

export async function testCards({get,post,rpc,owner,staffCall,call,admin,race}) {
  const root='/cards/batches', logs='/cards/query-logs'
  const who=(employeeName,employeeNo)=>({employeeName,employeeNo})
  const x=who('模拟同事甲','00001'), y=who('模拟同事乙','A-02'), z=who('模拟同事丙','DEPT_3')
  const row=(key,person=x)=>({...person,cardNumber:'DEMO-NO-'+key,cardPassword:'DEMO-PIN-'+key})
  const a1=row('A001'),a2=row('A002'),a3=row('A003',y),b1=row('B001')
  const bpath=b=>root+'/'+b.id
  const getRecords=b=>get(bpath(b)+'/records')
  const patch=(b,body,status)=>rpc('PATCH',bpath(b),{revision:b.revision,...body},status)
  const assign=(b,c,person,status)=>rpc('PATCH',bpath(b)+'/records/'+c.id,{revision:c.revision,...person},status)
  const current=async b=>(await get(root)).find(r=>r.id===b.id)
  const link=async b=>'/cards/public/'+(b?(await get(bpath(b)+'/qr')).token:'default')
  const info=async b=>call('','GET',await link(b))
  const pub=async (b,action,data,status)=>call('','POST',await link(b)+'/'+action,data,status)
  const query=(b,person=x,status)=>pub(b,'query',{...person,flow:2},status)
  const open=async b=>{await patch(b,{action:'publish'});return current(b)}
  const add=async(name,rows)=>current(await post(root,{name,rows}))
  const overview=async()=> (await get('/inventory/overview')).cards
  const prior=(await owner.query('select (select count(*) from inventory.movements) m,(select count(*) from award_cloud.logs) l')).rows[0]
  const granted=(await owner.query(`select has_function_privilege('anon','award_cloud.card_public(text,text,jsonb)','execute') a,
    has_function_privilege('authenticated','award_cloud.card_admin(text,text,jsonb,bigint)','execute') b,
    has_table_privilege('anon','award_cloud.card_changes','select') c,
    has_table_privilege('service_role','award_cloud.card_changes','update,delete') d,
    (select not relrowsecurity from pg_class where oid='award_cloud.card_changes'::regclass) e`)).rows[0]
  assert.deepEqual(Object.values(granted),[false,false,false,false,false])
  const [old]=await get(root)
  assert.deepEqual([old.name,old.phase,old.total,old.queried,old.viewed,old.confirmed,old.historical],['历史批次','OPEN',2,1,0,0,1])
  const page=(b,params={},status)=>post(bpath(b)+'/records/page',params,status)
  const eligible=(b,c,status)=>post(bpath(b)+'/records/eligible',{id:c.id,revision:c.revision},status)
  for(const op of ['page','eligible']){
    const url=bpath(old)+'/records/'+op
    await call('','POST',url,{},401)
    await staffCall('POST',url,{},403)
  }
  const [served,waiting]=await getRecords(old)
  const previous=await page(old,{keyword:' 001 ',status:'QUERIED'})
  assert.deepEqual([previous.total,previous.people,previous.summary.total],[1,1,2])
  assert.ok(previous.items[0].legacy && previous.items[0].locked)
  await eligible(old,served,409)
  await page(old,{size:101},409)
  await page(old,{status:'invalid'},409)
  assert.equal((await page(old,{keyword:'%'})).total,0)
  assert.equal(served.status,'QUERIED')
  assert.ok(served.locked && served.legacy && !served.confirmed_at && !served.viewed_at && served.queried_at)
  assert.ok(!waiting.locked && !waiting.legacy)
  await assign(old,served,z,409)
  const returning=who('旧同事1','001')
  const oldLookup=await query(old,returning)
  assert.equal(oldLookup.cards.length,1)
  assert.equal(oldLookup.cards[0].queriedAt,served.queried_at)
  const recover=await pub(old,'reveal',{...returning,cardId:served.id})
  assert.equal(recover.cardPassword,'OLD-DEMO-PIN-1')
  assert.equal(recover.cardNumber,'SAMPLE-0001')
  for(const [m,path] of [['GET',root],['GET',logs],['GET',bpath(old)+'/records'],['GET',bpath(old)+'/qr'],
    ['POST',root],['POST',root+'/preview'],['PATCH',bpath(old)],['PATCH',bpath(old)+'/records/'+waiting.id]]) {
    await staffCall(m,path,{},403)
    await call('',m,path,{},401)
  }
  assert.equal((await call(admin,'GET',root)).length,1)
  console.log('PASS old assignments, prior exposure, timestamps, permission boundaries, repeat access')

  const invalid=[
    [[a1,a1],'卡号重复'],[[a1,{...a2,cardPassword:a1.cardPassword.toLowerCase().replaceAll('-',' ')}],'卡密重复'],
    [[a1,{...a2,employeeName:'模拟同事乙'}],'不同姓名'],[[{...a1,employeeNo:'0000'}],'工号异常'],
    [[{...a1,employeeNo:'1.123E+13'}],'工号异常'],[[{...a1,employeeNo:' 01 02'}],'工号异常'],
    [[{...a1,employeeNo:'N/A'}],'工号异常'],[[{...a1,employeeNo:'A'.repeat(81)}],'工号异常'],
    [[{...a1,employeeNo:123}],'文本'],[[{...a1,cardPassword:''}],'为空'],[[{...a1,employeeName:'示例员工'}],'示例'],
    [[{...a1,cardPassword:'替换为卡密'}],'示例'],[[{...a1,cardNumber:'请替换卡号'}],'示例'],
    [[{...a1,cardNumber:'1.23456E+15'}],'科学计数'],[[{...a1,cardNumber:'sample0001'}],'卡号已在'],
    [[{...a1,cardPassword:'old demo pin 2'}],'卡密已在']
  ]
  for(const [rows,reason] of invalid){
    const body={name:'包含错误',rows:rows.map((r,n)=>({...r,rowNumber:n+7}))}
    const report=await post(root+'/preview',body)
    assert.ok(report.invalid>0 && report.errors[0].line===7 && report.errors[0].reason.includes(reason),reason)
    await post(root,body,409)
  }
  assert.equal((await get(root)).length,1)
  assert.deepEqual(await overview(),{total:2,viewed:1})
  const payload={name:'正常批次',rows:[a1,a2,a3]}
  const short=await post(root+'/preview',{name:'短编号',rows:[{...a1,cardNumber:'42'}]})
  assert.equal(short.samples[0].last4,'••••')
  assert.equal((await get('/health')).version,'3.6.0-inventory')
  const preview=await post(root+'/preview',payload)
  assert.deepEqual([preview.total,preview.people,preview.invalid],[3,2,0])
  assert.ok(!JSON.stringify(preview).includes('DEMO-'))
  const draft=await add(payload.name,payload.rows)
  assert.equal(draft.phase,'DRAFT')
  assert.equal((await info(draft)).ready,false)
  await query(draft,x,409)
  await post(root,{name:'跨批次重复',rows:[row('F000'),{...b1,cardPassword:a1.cardPassword}]},409)
  await post(root,{name:'跨批次重复',rows:[row('F000'),{...b1,cardNumber:a1.cardNumber}]},409)
  await post(root,{name:'正常批次',rows:[b1]},409)
  assert.deepEqual(await overview(),{total:5,viewed:1})
  console.log('PASS import preview, text fields, whole-batch rollback, normalized same/across batch number and password checks')

  const iso=ms=>new Date(Date.now()+ms).toISOString(),future=iso(86400000),later=iso(172800000),past=iso(-86400000)
  await patch(draft,{action:'publish',closesAt:past},409)
  await patch(draft,{action:'save',opensAt:future,closesAt:future},409)
  await patch(draft,{action:'save',opensAt:later,closesAt:future},409)
  await patch(draft,{action:'save',opensAt:future,closesAt:later})
  await patch(draft,{action:'publish'},409)
  const scheduled=await open(await current(draft))
  assert.equal(scheduled.phase,'SCHEDULED')
  assert.equal((await info(scheduled)).ready,false)
  await query(scheduled,x,409)
  await patch(scheduled,{action:'save',opensAt:null})
  const a=await current(draft), b=await open(await add('另一批次',[b1]))
  assert.equal(a.phase,'OPEN')
  assert.ok((await info(a)).ready)
  await query(a,who('模拟同事甲','1'),409)
  await query(a,who('模拟同事甲',''),409)
  await pub(a,'query',x,409)
  const discover=await query(null)
  assert.equal(discover.batches.length,2)
  assert.equal(discover.cards,undefined)
  assert.equal((await current(a)).queried,0)
  const qs=await Promise.all([query(a),query(a)])
  assert.deepEqual(qs[0].cards,qs[1].cards)
  assert.equal(qs[0].cards.length,2)
  assert.ok(!JSON.stringify(qs[0]).includes('DEMO-'))
  assert.ok(qs[0].cards.every(c=>c.status==='QUERIED' && !c.cardNumber && !c.cardPassword))
  assert.equal((await current(b)).queried,0)
  const [first,second]=qs[0].cards
  const one={...x,cardId:first.id}, two={...x,cardId:second.id}
  await pub(a,'confirm',one,409)
  await pub(a,'viewed',one,409)
  await pub(b,'reveal',one,409)
  await pub(a,'reveal',{...one,...y},409)
  const issued=await pub(a,'reveal',one)
  assert.equal(issued.cardPassword,a1.cardPassword)
  assert.deepEqual(Object.keys(issued).sort(),['cardNumber','cardPassword','receipt'])
  const [locked,free]=await getRecords(a)
  assert.ok(locked.locked && !locked.viewed_at && locked.status==='QUERIED')
  assert.ok(!free.locked && !free.legacy)
  await eligible(a,locked,409)
  assert.deepEqual((await eligible(a,free)).map(c=>c.id),[free.id])
  await eligible(b,free,409)
  await assign(a,locked,z,409)
  await pub(a,'confirm',one,409)
  await pub(a,'viewed',{...two,receipt:issued.receipt},409)
  const viewed=await pub(a,'viewed',{...one,receipt:issued.receipt})
  assert.equal(viewed.status,'VIEWED')
  const confirmed=await Promise.all([pub(a,'confirm',one),pub(a,'confirm',one)])
  assert.equal(confirmed[0].status,'CONFIRMED')
  assert.deepEqual(confirmed[0],confirmed[1])
  const again=await pub(a,'reveal',one)
  assert.equal(again.cardPassword,issued.cardPassword)
  assert.deepEqual(await pub(a,'viewed',{...one,receipt:again.receipt}),confirmed[0])
  assert.deepEqual((await query(a)).cards[0],confirmed[0])
  const currentPage=await page(a,{size:1,status:'QUERIED',keyword:'00001'})
  const card=currentPage.items[0]
  assert.deepEqual([currentPage.total,currentPage.people,currentPage.summary.partial,card.position,card.person_total,card.person_confirmed],[1,1,1,2,2,1])
  assert.ok(!/DEMO-|cardPassword|card_data|cardNumber|employee_hash|receipt|secret_issued_at/.test(JSON.stringify(currentPage)))
  await assign(a,free,who('任意同事',y.employeeNo),409)
  await assign(b,free,z,409)
  await assign(a,free,z)
  await eligible(a,free,409)
  assert.equal((await page(a,{keyword:'dept_3'})).items[0].id,free.id)
  assert.equal((await page(a,{keyword:'00001'})).total,1)
  await assign(a,free,y,409)
  await pub(a,'reveal',two,409)
  const moved=(await getRecords(a)).find(r=>r.id===free.id)
  assert.equal(moved.status,'UNQUERIED')
  assert.equal(moved.queried_at,null)
  assert.equal((await query(a,z)).cards.length,1)
  assert.equal((await query(a)).cards.length,1)
  console.log('PASS individual batch discovery, reveal acknowledgment, explicit confirmation, immutable timestamps and reassignment')

  await patch(a,{action:'pause'})
  const paused=await current(a)
  assert.equal(paused.phase,'PAUSED')
  assert.equal((await query(null)).batches.length,1)
  await query(a,x,409)
  for(const op of ['reveal','viewed','confirm']) await pub(a,op,{...one,receipt:issued.receipt},409)
  await patch(paused,{action:'resume'})
  await patch(await current(a),{action:'save',closesAt:past})
  const expired=await current(a)
  assert.equal(expired.phase,'ENDED')
  await query(a,x,409)
  await pub(a,'reveal',one,409)
  await patch(expired,{action:'save',closesAt:null})
  const extended=await current(a)
  assert.equal(extended.phase,'PAUSED')
  await patch(extended,{action:'resume'})
  assert.deepEqual((await query(a)).cards[0],confirmed[0])
  const history=await rpc('GET',logs,{batchId:a.id,pageSize:100})
  assert.ok(history.items.every(l=>l.card_refs.every(ref=>ref.batch_id===a.id)))
  assert.ok(history.items.some(l=>l.action==='CONFIRM') && history.items.some(l=>l.action==='VIEWED'))
  assert.ok(!/(DEMO-|cardPassword|receipt)/.test(JSON.stringify([history,await getRecords(a)])))
  const multi=await open(await add('改名复核测试',[row('F005'),row('F006'),row('F007')]))
  const trio=await getRecords(multi)
  const group=trio.map(({id,revision})=>({id,revision}))
  const newName=who('模拟甲改名',x.employeeNo)
  await assign(multi,trio[0],newName,409)
  await assign(multi,trio[0],{...newName,group:group.slice(0,2)},409)
  const saved=await assign(multi,trio[0],{...newName,group})
  assert.equal(saved.updated,3)
  assert.equal((await page(multi,{keyword:'模拟甲改名',page:2,size:1})).items[0].position,2)
  assert.equal((await page(multi,{keyword:'模拟同事甲'})).total,0)
  await query(multi,x,409)
  assert.equal((await query(multi,newName)).cards.length,3)
  const beforeReveal=(await getRecords(multi)).map(({id,revision})=>({id,revision}))
  await pub(multi,'reveal',{...newName,cardId:trio[1].id})
  await assign(multi,beforeReveal[0],{...z,group:beforeReveal},409)
  assert.equal((await getRecords(multi)).filter(r=>r.employee_no===newName.employeeNo).length,3)
  const unlocked=beforeReveal.filter(r=>r.id!==trio[1].id)
  const changed=await assign(multi,unlocked[0],{...z,group:unlocked})
  assert.equal(changed.updated,2)
  assert.equal((await query(multi,z)).cards.length,2)
  assert.equal((await query(multi,newName)).cards.length,1)
  const currentB=(await query(b)).cards[0], [original]=await getRecords(b)
  await race(()=>assign(b,original,z),()=>pub(b,'reveal',{...x,cardId:currentB.id}))
  const [after]=await getRecords(b)
  if(after.locked) {assert.equal(after.employee_no,x.employeeNo);await assign(b,after,z,409)}
  else {assert.equal(after.employee_no,z.employeeNo);await pub(b,'reveal',{...x,cardId:currentB.id},409)}
  await race(()=>post(root,{name:'竞争一',rows:[row('Z998')]}),
    ()=>post(root,{name:'竞争二',rows:[{...row('Z999'),cardPassword:row('Z998').cardPassword}]}))
  assert.deepEqual((await owner.query('select (select count(*) from inventory.movements) m,(select count(*) from award_cloud.logs) l')).rows[0],prior)
  assert.equal((await owner.query('select count(*)::int n from award_cloud.card_changes where card_id=$1',[free.id])).rows[0].n,1)
  console.log('PASS batch deadline, pause/resume, edit vs reveal, concurrent duplicate import, audit and inventory isolation')
}
