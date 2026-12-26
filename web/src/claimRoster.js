import {departmentLabel} from './department.js'
import {inspectRoster} from './reconciliation.js'
import {when} from './domain.js'

// Order by department, then name and full employee number. Never group by
// a display name or by a masked number. Input is scoped to a single activity.
const byText=new Intl.Collator('zh-CN',{numeric:true})
export const quantity=rows=>rows.reduce((sum,r)=>sum+r.quantity,0)
export const progress=p=>p.conflict?'工号冲突，待核对':p.partial?'部分已领':'全部未领'
export const modeName=r=>r.manual_claim?'后台手动核销':r.pickup_department?'一键代领':r.claim_mode==='SELF_CLAIM'?'员工自领取':'工作人员核销'
export const matches=(term,...fields)=>{
  const key=term.trim().toLowerCase()
  return !key || fields.some(v=>String(v??'').toLowerCase().includes(key))
}
export function waitingPeople(records,conflicts=inspectRoster(records).conflicts) {
  const taken=new Set(records.filter(r=>r.status==='CLAIMED').map(r=>r.employee_no))
  const people=new Map()
  for(const r of records){
    if(r.status!=='WAITING') continue
    const key=r.employee_no
    if(!people.has(key)) people.set(key,{employee_no:key,names:new Set(),departments:new Set(),
      records:[],partial:!conflicts.has(key)&&taken.has(key),quantity:0})
    const person=people.get(key)
    person.names.add(r.employee_name)
    if(r.department) person.departments.add(r.department)
    person.records.push(r)
    person.quantity+=r.quantity
  }
  const result=[...people.values()].map(({names,departments,...p})=>({...p,
    employee_name:[...names].join(' / '),department:[...departments].join(' / '),departments:[...departments],
    conflict:conflicts.has(p.employee_no),prizes:p.records.map(r=>r.prize_name+' × '+r.quantity).join('、')}))
  return result.sort((a,b)=>byText.compare(a.department,b.department)||byText.compare(a.employee_name,b.employee_name)
    ||byText.compare(a.employee_no,b.employee_no))
}
export function waitingBook(people) {
  return [[departmentLabel,'姓名','工号','领取进度','未领奖品及数量','未领件数'],
    people.map(p=>[p.department,p.employee_name,p.employee_no,progress(p),p.prizes,p.quantity])]
}
export function issuedBook(activity,rows) {
  return [['活动','姓名','工号',departmentLabel,'奖品名称','数量','领取方式','一键代领部门','实际领取人','实际领取工号','模式','批次','领取时间','核销人员','备注'],
    rows.map(r=>[activity,r.employee_name,r.employee_no,r.department,r.prize_name,r.quantity,
      r.claim_type==='PROXY'?'代领':'本人',r.pickup_department||'',r.actual_receiver,r.actual_receiver_no,
      modeName(r),r.claim_batch_id||'',when(r.claimed_time),r.staff_name,r.remark])]
}
export function adjustmentBook(rows) {
  return [['调整时间','操作','操作人','姓名','工号',departmentLabel,'奖品名称','数量','原因','流水号','领取人','领取人工号','核销人员','核销时间','核销批次','核销备注'],
    rows.map(r=>[when(r.created_at),r.action==='CLAIM'?'手动核销':'撤销核销',r.actor,r.employee_name,r.employee_no,
      r.department,r.prize_name,r.quantity,r.reason,r.movement_id,r.actual_receiver,r.actual_receiver_no,r.original_staff,
      when(r.original_time),r.original_batch||'',r.original_remark||''])]
}
