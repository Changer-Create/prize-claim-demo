// Only the source route may be stored in history. Identity is handed to the next
// view once, in memory, and never includes colleagues, selections or prize data.
let transfer
const activityPath=/^\/activity\/[a-f0-9]{48}$/
const safeOrigin=path=>typeof path==='string' && activityPath.test(path)?path:'/global-claim'

export function ticketRoute(path,person,departmentActivity) {
  const origin=safeOrigin('/activity/'+(departmentActivity || person.activityToken))
  const {employeeName,employeeNo}=person
  transfer={path,context:{origin,employeeName,employeeNo,department:Boolean(departmentActivity)}}
  return {path,state:{claimOrigin:origin}}
}

export function takeClaimContext(path) {
  const context=transfer?.path===path?transfer.context:undefined
  transfer=undefined
  return context
}

export function queryRoute(context,previous) {
  const path=safeOrigin(context?.origin || previous)
  transfer=context?.origin===path?{path,context}:undefined
  return path
}
