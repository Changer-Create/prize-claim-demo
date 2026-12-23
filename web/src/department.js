export const departmentLabel = '部门（旗下公司）'
export const departmentColumns = ['姓名', '工号', departmentLabel]
export const departmentAliases = [departmentLabel, '部门(旗下公司)', '部门', '旗下公司', '一级部门']
export const clean = value => String(value ?? '').trim()
export const unassigned = value => !clean(value) || ['—','-','待确认','待核实','待核对','未知','未匹配','未填写','未分配','待补充'].includes(clean(value))

// Retain line identities, not a count of unique names. In particular, two
// coworkers can have both the same name and the same masked employee number.
export function groupPrizes(records) {
  const groups = new Map()
  for (const row of records) {
    const key = JSON.stringify([row.prize_name, row.unit])
    if (!groups.has(key)) groups.set(key, {key, name:row.prize_name, unit:row.unit || '件', quantity:0})
    groups.get(key).quantity += Number(row.quantity)
  }
  return [...groups.values()]
}

export function selectionBody(person, option, records) {
  const recordIds = records.map(r => r.id)
  if (!option?.activityToken || !option.department) throw new Error('请选择活动和部门')
  if (!recordIds.length || recordIds.length > 1000) throw new Error('请选择 1 至 1000 条待领取记录')
  if (new Set(recordIds).size !== recordIds.length) throw new Error('勾选有重复，请刷新清单')
  return {
    receiverName: clean(person.employeeName), receiverEmployeeNo: clean(person.employeeNo),
    activityToken: option.activityToken, department: option.department, recordIds,
    recordRevisions: Object.fromEntries(records.map(r => [r.id, r.claim_revision]))
  }
}

export function rosterGroups(roster) {
  const groups = new Map()
  for (const row of roster) {
    const no = clean(row.employee_no)
    if (!groups.has(no)) groups.set(no, [])
    groups.get(no).push(row)
  }
  return groups
}

export function departmentSheet(roster) {
  return [...rosterGroups(roster)].filter(([,rows]) => rows.some(r => r.status !== 'CLAIMED'))
    .map(([no, rows]) => {
      const depts = new Set(rows.map(r => clean(r.department)).filter(s => !unassigned(s)))
      const names = new Set(rows.map(r => clean(r.employee_name)))
      return [names.size === 1 ? rows[0].employee_name : '', no, depts.size === 1 ? [...depts][0] : '']
    })
}

export function planDepartments(sheet, roster) {
  const groups = rosterGroups(roster)
  const unique = new Map()
  let skipped = 0
  for (const [index,row] of sheet.entries()) {
    const employeeName = clean(row['姓名']), employeeNo = clean(row['工号']), department = clean(row[departmentLabel])
    const error = message => { throw new Error('第 '+(index+2)+' 行'+message) }
    if (!department) { skipped++; continue }
    if (!employeeName || !employeeNo) error('缺少姓名或工号')
    if (unassigned(department) || [...department].length > 120 || /[\x00-\x1f\x7f]/.test(department)) error('部门未核实或格式不正确')
    const current = groups.get(employeeNo)
    if (!current || current.some(r => clean(r.employee_name) !== employeeName)) error('姓名和工号与本场名单不匹配，请检查前导零')
    if (unique.has(employeeNo) && unique.get(employeeNo).department !== department) error('同一工号填写了不同部门')
    if (current.some(r => r.status === 'CLAIMED' && clean(r.department) && clean(r.department) !== department)) error('与已领取记录的部门不一致')
    unique.set(employeeNo, {employeeName, employeeNo, department})
  }
  const rows = [], preview = []
  let changed = 0
  for (const person of unique.values()) {
    const current = groups.get(person.employeeNo)
    const edits = current.filter(r => r.status !== 'CLAIMED' && r.department !== person.department)
    if (!edits.length) continue
    const previous = current.map(r => ({id:r.id,status:r.status,revision:r.claim_revision ?? 0,department:r.department}))
    rows.push({...person, previous})
    changed += edits.length
    preview.push({...person, before:[...new Set(edits.map(r => r.department || '未填写'))].join('、'), count:edits.length})
  }
  return {rows, preview, changed, skipped}
}
