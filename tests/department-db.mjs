import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { departmentLabel, planDepartments, selectionBody } from '../web/src/department.js'

export async function testDepartments({owner, event, win, postItem, balance, get, post, rpc, staffCall, pub, call, race, edit, del}) {
  const root = a => '/activities/'+a.id
  const one = await postItem({name:'试用杯',for_prize:true,unit:'只',opening:40})
  const two = await postItem({name:'试用礼盒',for_prize:true,unit:'盒',opening:40})
  let a = await event('新年分享', {status:'NOT_STARTED'})
  const other = await event('另一场分享', {allow_department_proxy:false})
  const dept = '研发中心', company = '南方分公司'
  const receiver = {employeeName:'张甲',employeeNo:'00101'}
  const entry = (employeeName,employeeNo,department,prizeName=one.name,quantity=1) =>
    ({employeeName,employeeNo,department,prizeName,quantity})
  const pending = (employee_name,employee_no,department) =>
    ({employee_name,employee_no,department,prize_name:'未定款',quantity:3})
  const roster = async () => {
    const {records,pending} = await get(root(a)+'/roster')
    return [...records,...pending.map(p=>({...p,status:'PENDING'}))]
  }
  const before = (await owner.query(`select has_function_privilege('anon','inventory.department_pickup(jsonb,boolean)','execute') a,
    has_function_privilege('authenticated','inventory.pickup_lines(bigint,text)','execute') b,
    has_column_privilege('service_role','inventory.pending_prizes','quantity','UPDATE') c`)).rows[0]
  assert.deepEqual(Object.values(before),[false,false,false])
  const verified = (person=receiver,activity=a,status) => pub('query',{activityToken:activity.public_token,...person},status)
  const args = (activity=a) => ({activityToken:activity.public_token,receiverName:receiver.employeeName,
    receiverEmployeeNo:receiver.employeeNo,department:dept})
  const lookup = (extra={},status) => pub('department-list',{...args(),...extra},status)
  const create = (body,status) => pub('department-batches',body,status)
  const batch = value => '/claim-batches/'+value.batchToken
  const confirm = (value,status) => staffCall('POST',batch(value)+'/confirm',{remark:'现场核实'},status)
  const view = (value,status) => staffCall('GET',batch(value),{},status)
  const backfill = (employeeName,employeeNo,value) => ({姓名:employeeName,工号:employeeNo,[departmentLabel]:value})
  const list = [entry('张甲','00101',''),entry('李乙','00102',dept,one.name,2),entry('李乙','00102',dept,two.name,3),
    entry('李乙','00202',dept,two.name,2),entry('周丙','00103',company),entry('冯丁','00104',''),
    entry('孙戊','00105',dept),entry('王己','00106',dept)]
  await post(root(a)+'/import',{rows:list})
  await post(root(a)+'/pending',{rows:[pending('张甲','00101',''),pending('陈庚','00107',''),
    pending('孙戊','00105',company)]})
  await post(root(a)+'/pending',{rows:[pending('另一个人','00106',dept)]},409)
  // Restore a genuine legacy conflict through the package path.
  const legacy=await get(root(a)+'/package')
  legacy.pending.push(pending('另一个人','00106',dept))
  await del(root(a))
  const restoredDraft=await post('/activities/package-import',{package:legacy})
  a=(await get('/activities')).find(x=>x.id===restoredDraft.id)
  const changes = root(a)+'/departments'
  await win(other,entry('张甲','00101',dept))
  await win(other,entry('别场','00108',dept))
  assert.equal((await verified()).pickupOptions.length,0)
  assert.equal((await verified(receiver,other)).pickupOptions.length,0)
  await lookup({},409)
  await lookup(args(other),409)
  const p = planDepartments([backfill('张甲','00101',dept),backfill('陈庚','00107',dept)],await roster())
  assert.equal(p.rows.length,2)
  await call('','POST',changes,{rows:p.rows},401)
  await staffCall('POST',changes,{rows:p.rows},403)
  await post(changes,{rows:[p.rows[0],p.rows[0]]},409)
  await post(changes,{rows:[p.rows[0],{...p.rows[1],employeeName:'填错'}]},409)
  await post(changes,{rows:[{...p.rows[0],previous:[]}]},409)
  assert.equal((await roster()).find(r=>r.employee_no===receiver.employeeNo).department,'')
  const movements = async ()=>(await owner.query('select count(*) n from inventory.movements')).rows[0].n
  const initial = await movements()
  assert.deepEqual(await post(changes,{rows:p.rows}),{people:2,records:1,pending:2})
  assert.equal(await movements(),initial)
  await post(changes,{rows:p.rows},409)
  await lookup({},409)
  a=await edit(a,{status:'ACTIVE'})
  const conflictPage=await post(root(a)+'/roster-page',{view:'waiting',status:'CONFLICT'})
  assert.equal(conflictPage.total,1)
  assert.equal(conflictPage.rows[0].employee_no,'00106')
  assert.ok(conflictPage.rows[0].conflict)
  const problem=(await get(root(a)+'/claim-register')).records.find(r=>r.employee_no==='00106')
  await post(root(a)+'/claim-adjustments',{action:'CLAIM',claimType:'SELF',reason:'核对冲突',activityStatus:'ACTIVE',
    rows:[{id:problem.id,revision:problem.claim_revision}],requestId:randomUUID()},409)
  assert.equal((await roster()).find(r=>r.id===problem.id && r.employee_no==='00106').status,'WAITING')
  const verifiedA=await verified()
  const [option] = verifiedA.pickupOptions
  assert.equal(verifiedA.canRelaxedProxy,false)
  assert.deepEqual(option,{activityToken:a.public_token,activityName:a.name,department:dept})
  assert.deepEqual((await pub('global-query',receiver)).pickupOptions,[option])
  assert.equal((await verified({...receiver,employeeNo:'00102'})).pickupOptions.length,0)
  for (const [employeeName,employeeNo] of [['冯丁','00104'],['孙戊','00105'],['王己','00106']]) {
    assert.equal((await verified({employeeName,employeeNo})).pickupOptions.length,0)
    await lookup({receiverName:employeeName,receiverEmployeeNo:employeeNo},409)
  }
  const pendingUser={employeeName:'陈庚',employeeNo:'00107'}
  const onlyPending=await verified(pendingUser)
  assert.equal(onlyPending.employeeExists,false)
  assert.deepEqual(onlyPending.pickupOptions,[option])
  await lookup({department:company},409)
  await lookup({department:''},409)
  await lookup({receiverName:'冒名'},409)
  await lookup({receiverEmployeeNo:'00102'},409)
  await lookup({activityToken:'bad'},409)
  await lookup({activityToken:null},409)
  const {people} = await lookup()
  assert.equal(people.length,3)
  assert.equal(people[0].isSelf,true)
  assert.equal(new Set(people.map(p=>p.key)).size,3)
  assert.equal(people.filter(p=>p.name==='李乙').length,2)
  assert.equal(people.flatMap(p=>p.records).length,4)
  assert.doesNotMatch(JSON.stringify(people),/claim_token|employee_no|employeeNo|未定款|周丙|别场|陈庚|孙戊|王己|00102/)
  const selected = people.find(p=>p.records.length===2).records
  const good = selectionBody(receiver,option,selected)
  await create({...good,department:company},409)
  await create({...good,recordIds:[]},409)
  await create({...good,recordIds:[selected[0].id,selected[0].id]},409)
  await create({...good,recordRevisions:{}},409)
  await create({...good,recordIds:Array(1001).fill(selected[0].id)},409)
  const outside = (await roster()).find(r=>r.department===company && r.status==='WAITING')
  const elsewhere = (await get(root(other)+'/records'))[0]
  for(const row of [outside,elsewhere]) await create(selectionBody(receiver,option,[...selected,row]),409)
  await pub('claim-batches',{...args(),recordIds:good.recordIds},409)
  await pub('proxy-query-batch',{...args(),people:[{employeeName:'李乙',employeeNo:'00102'}]},409)
  // No batch can be issued before the receiver has confirmed a current member selection.
  await create({...good,recordIds:null},409)
  await create({...good,recordIds:[null]},409)
  await create({...good,receiverName:''},409)
  await create({...good,recordIds:[-1]},409)
  await create({...good,activityToken:other.public_token},409)
  const disabled=await create(good)
  await call('','GET',batch(disabled),{},401)
  a=await edit(a,{allow_department_proxy:false})
  await lookup({},409)
  await confirm(disabled,409)
  a=await edit(a,{allow_department_proxy:true})
  await view(disabled,409)
  const switched=await create(good)
  a=await edit(a,{claim_mode:'SELF_CLAIM'})
  await lookup({},409)
  await confirm(switched,409)
  a=await edit(a,{claim_mode:'STAFF_VERIFY'})
  const stale=await create(good)
  const byReceiver = async value => post(changes,{rows:planDepartments([backfill('张甲','00101',value)],await roster()).rows})
  await byReceiver(company)
  await lookup({},409)
  await confirm(stale,409)
  await byReceiver(dept)
  await view(stale,409)
  const old=await create(good)
  const oldWin=selected[0]
  await rpc('PUT',root(a)+'/records/'+oldWin.id,entry('李乙','00102',dept,oldWin.prize_name,oldWin.quantity))
  await view(old,409)
  await create(good,409)
  const samePeople=(await lookup()).people
  const fresh=samePeople.find(p=>p.records.length===2).records
  const solo=samePeople.find(p=>!p.isSelf && p.records.length===1).records[0]
  const mine=samePeople[0].records[0]
  const all=await create(selectionBody(receiver,option,[mine,...fresh,solo]))
  const partial=await create(selectionBody(pendingUser,option,[fresh.find(r=>r.quantity===2)]))
  const publicValue=await call('','GET','/public/batches/'+partial.batchToken)
  assert.equal(publicValue.pickup_department,dept)
  assert.doesNotMatch(JSON.stringify(publicValue),/00107|00102|claim_token/)
  assert.equal((await view(partial)).records[0].employee_no,'00102')
  assert.equal((await view(partial)).receiver_employee_no,'00107')
  const ledgerBefore=await movements()
  const first=await race(()=>confirm(partial),()=>confirm(partial))
  assert.equal(first.quantity,2)
  await confirm(all,409)
  await view(all,409)
  await create(selectionBody(receiver,option,fresh),409)
  assert.equal(Number(await movements())-Number(ledgerBefore),1)
  const left=(await lookup()).people
  assert.equal(left.flatMap(p=>p.records).length,3)
  const last=await create(selectionBody(receiver,option,left.flatMap(p=>p.records)))
  assert.equal((await confirm(last)).quantity,6)
  assert.equal((await view(last)).status,'COMPLETED')
  await confirm(last,409)
  assert.deepEqual((await lookup()).people,[])
  const logs=await get(root(a)+'/claims')
  assert.equal(logs.length,4)
  assert.ok(logs.every(r=>r.pickup_department===dept && r.department===dept && r.claim_mode==='STAFF_VERIFY'))
  assert.equal(logs.filter(r=>r.claim_type==='SELF').length,1)
  assert.equal(logs.filter(r=>r.actual_receiver_no==='00107').length,1)
  await balance(one,37,6)
  await balance(two,35,0)
  assert.equal((await roster()).filter(r=>r.status==='PENDING').length,4)
  assert.equal((await get(root(other)+'/claims')).length,0)
  const archive=await get(root(a)+'/package')
  archive.activity.name='代领历史 '+randomUUID()
  archive.activity.status='ENDED'
  const restored=await post('/activities/package-import',{package:archive})
  assert.ok((await get(root(restored)+'/claims')).every(r=>r.pickup_department===dept))
  await edit(a,{status:'ENDED'})
  await lookup({},409)
  await post(changes,{rows:p.rows},409)
  await del(root(other))
  console.log('PASS departmental selection, masked identities, pending members, snapshot edits, authorization, replay, concurrency and archival')
}
