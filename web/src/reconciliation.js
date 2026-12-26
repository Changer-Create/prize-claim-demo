import {unassigned} from './department.js'

function collect(map,key,value){
  if(!map.has(key)) map.set(key,new Set())
  map.get(key).add(value)
}

// Never parse employee numbers as numbers. Names alone are not an identity.
export function inspectRoster(rows){
  const names=new Map(),numbers=new Map(),departments=new Map(),awards=new Set()
  const conflicts=new Set(),issues=[]
  for(const {employee_no:no,employee_name:name,department,prize_name} of rows){
    collect(names,no,name)
    collect(numbers,name,no)
    if(!unassigned(department)) collect(departments,no,department)
    const key=JSON.stringify([no,prize_name])
    if(awards.has(key)) issues.push({no,name,prize:prize_name,issue:'同工号重复奖品',block:true})
    awards.add(key)
  }
  for(const [no,set] of names){
    const name=[...set].join(' / ')
    if(set.size>1){
      conflicts.add(no)
      issues.push({no,name,issue:'同工号不同姓名',block:true})
    }
    if(departments.get(no)?.size>1) issues.push({no,name,issue:'部门不一致 · '+[...departments.get(no)].join(' / ')})
    if(/^\d+\.\d+|^\d+e[+-]?\d+$/i.test(no)) issues.push({no,name,issue:'工号格式异常，请核对原始文本'})
  }
  for(const [name,set] of numbers) if(set.size>1)
    for(const no of set) issues.push({no,name,issue:'同名不同工号，请核对'})
  return {conflicts,issues}
}

export function checkIncoming(existing,incoming){
  const seen=new Set(existing.map(r=>JSON.stringify([r.employee_no,r.prize_name])))
  const names=new Map()
  for(const r of existing) collect(names,r.employee_no,r.employee_name)
  const added=new Set()
  const normalized=incoming.map((row,i)=>{
    const no=row.employeeNo.trim(),name=row.employeeName.trim(),prize=row.prizeName.trim()
    const key=JSON.stringify([no,prize])
    const at=row.line?'第 '+row.line+' 行':'第 '+(i+1)+' 条'
    if(names.has(no) && (!names.get(no).has(name)||names.get(no).size>1))
      throw new Error(at+'工号 '+no+' 对应不同姓名，请核对 '+[...names.get(no),name].join(' / '))
    if(seen.has(key)) throw new Error(at+'工号 '+no+' 和奖品重复，请核对已有记录和本次名单')
    collect(names,no,name)
    seen.add(key)
    added.add(no)
    return {employee_no:no,employee_name:name,prize_name:prize,department:row.department}
  })
  return inspectRoster([...existing,...normalized]).issues.filter(r=>added.has(r.no))
}

export function reconcile(snapshot){
  const {records,pending}=snapshot.roster
  const roster=inspectRoster([...records,...pending])
  const issues=snapshot.issues.map(r=>({no:r.employee_no,name:r.employee_name,prize:r.prize_name||r.item,
    issue:r.issue,record:r.record_id,movement:r.movement_id}))
  const items=snapshot.items.map(i=>{
    const expected=snapshot.status==='ENDED'?0:i.waiting
    const errors=[]
    if(i.issued!==i.claimed) errors.push('净出库与已领不符')
    if(i.held!==expected) errors.push('预留不符')
    if(i.assigned!==i.stock_total || i.stock_claimed!==i.claimed || i.stock_waiting!==i.waiting)
      errors.push('活动库存与名单不符')
    for(const issue of errors) issues.push({prize:i.name,issue})
    return {...i,expected,errors}
  })
  const sum=key=>items.reduce((s,i)=>s+i[key],0)
  const people=new Map()
  for(const r of records) collect(people,r.employee_no,r.status)
  for(const r of pending) collect(people,r.employee_no,'PENDING')
  const counts={complete:0,partial:0,waiting:0,pending:0,conflict:0}
  for(const [no,states] of people){
    if(roster.conflicts.has(no)) counts.conflict++
    else if(states.has('WAITING')) counts[states.has('CLAIMED')?'partial':'waiting']++
    else if(states.has('PENDING')) counts.pending++
    else counts.complete++
  }
  return {items,issues,checks:roster.issues,counts,people:people.size,assigned:sum('assigned'),
    claimed:sum('claimed'),waiting:sum('waiting'),issued:sum('issued'),held:sum('held'),
    pending:pending.reduce((n,p)=>n+p.quantity,0)}
}
