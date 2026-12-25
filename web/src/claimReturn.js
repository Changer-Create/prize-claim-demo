// Only the source route may be stored in history. Identity is handed to the next
// view once, in memory, and never includes colleagues, selections or prize data.
let transfer
const activityPath=/^\/activity\/[a-f0-9]{48}$/
const safeOrigin=path=>typeof path==='string' && activityPath.test(path)?path:'/global-claim'

export function ticketRoute(path,person,departmentActivity,access) {
  const origin=safeOrigin('/activity/'+(departmentActivity || person.activityToken))
  const {employeeName,employeeNo}=person
  transfer={path,context:{origin,employeeName,employeeNo,department:Boolean(departmentActivity),
    ...(access?{canDepartment:!!access.department,canManual:!!access.manual}:{})}}
  return {path,state:{claimOrigin:origin}}
}

// A receipt (including one opened from a shared URL) is not proof of identity.
// Missing in-memory context always goes through the name and number form.
export function pickupRoute(context,previous,method) {
  const origin=safeOrigin(context?.origin || previous)
  const identity=context?.origin===origin?context:null
  transfer={path:origin,context:{origin,employeeName:identity?.employeeName||'',employeeNo:identity?.employeeNo||'',
    department:method==='department',manual:method==='manual',continuing:true}}
  return origin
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
