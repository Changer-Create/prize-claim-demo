import {download} from './client.js'
import {issuedBook,waitingBook,waitingPeople,adjustmentBook} from '../claimRoster.js'
import {when} from '../domain.js'

export function sheetsFor(s,r){
  const pending=s.roster.pending.map(p=>({...p,status:'PENDING'}))
  const all=[...s.roster.records,...pending]
  const sheet=(sheet,[head,rows])=>({sheet,stickyRowsCount:1,columns:head.map(()=>({width:23})),
    data:[head.map(value=>({value,fontWeight:'bold',backgroundColor:'#EDF1F6'})),...rows.map(row=>row.map(v=>v??''))]})
  return [
    sheet('活动汇总',[['项目','结果'],[['活动',s.name],['核对时间',when(s.asOf)],['正式名单件数',r.assigned],
      ['已领',r.claimed],['待领',r.waiting],['待分配',r.pending],['净出库',r.issued],['预留',r.held],
      ['全部领完人数',r.counts.complete],['部分已领人数',r.counts.partial],['全部未领人数',r.counts.waiting],
      ['仅剩待分配人数',r.counts.pending],['冲突工号数',r.counts.conflict],['账目异常',r.issues.length],['名单提醒',r.checks.length]]]),
    sheet('奖品对账',[['奖品','应发','已领','待领','净出库','应预留','实际预留','活动库存总数','库存已领','库存剩余','核对结果'],
      r.items.map(i=>[i.name,i.assigned,i.claimed,i.waiting,i.issued,i.expected,i.held,i.stock_total,i.stock_claimed,i.stock_waiting,i.errors.join('、')||'相符'])]),
    sheet('核对清单',[['事项','姓名','工号','奖品','记录号','流水号'],[...r.issues,...r.checks].map(i=>[i.issue,i.name,i.no,i.prize,i.record,i.movement])]),
    sheet('已领明细',issuedBook(s.name,all.filter(p=>p.status==='CLAIMED'))),
    sheet('未领名单',waitingBook(waitingPeople(all))),
    sheet('待分配',[['姓名','工号','部门','奖品','数量'],pending.map(p=>[p.employee_name,p.employee_no,p.department,p.prize_name,p.quantity])]),
    sheet('核销调整',adjustmentBook(s.history))]
}
export async function exportAudit(s,r){
  const write=(await import('write-excel-file/browser')).default
  const file=await write(sheetsFor(s,r),{worker:false}).toBlob()
  download(file,'实物对账-'+s.name+'.xlsx')
}
