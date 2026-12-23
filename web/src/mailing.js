import { when } from './domain.js'
import { departmentAliases } from './department.js'

export const mailingHeaders=['姓名','工号','部门']
export const shippingHeaders=['姓名','工号','部门','收件人','手机号','省市区','详细地址','登记时间','京东下单复制']
const cell=v=>String(v??'').trim()
const single=v=>cell(v).replace(/\s+/g,' ')
export function mailRows(sheet) {
  const [head,...lines]=sheet
  if(!head)throw new Error('请先填写登记名单')
  const columns=head.map(cell)
  function locate(names,label,required=true) {
    const matches=columns.flatMap((column,index)=>names.includes(column)?[index]:[])
    if(matches.length>1)throw new Error('有多个“'+label+'”列，请只保留一个')
    if(required&&!matches.length)throw new Error('缺少“'+label+'”列')
    return matches[0]
  }
  const name=locate(['姓名','员工姓名'],'姓名')
  const no=locate(['工号','员工工号','员工编号'],'工号')
  const dept=locate([...departmentAliases,'所属部门'],'部门',false)
  const entries=new Map()
  let count=0
  lines.forEach((row,index)=>{
    const employeeName=cell(row[name]), employeeNo=cell(row[no]), department=cell(row[dept])
    if(!employeeName&&!employeeNo&&!department)return
    const prefix='第 '+(index+2)+' 行'
    if(!employeeName||!employeeNo)throw new Error(prefix+'请填写姓名和工号')
    if(employeeName.length>60||employeeNo.length>48||department.length>100||/[\x00-\x1f\x7f]/.test(employeeName+employeeNo+department))
      throw new Error(prefix+'请核对字段长度，单元格内不能换行')
    if(typeof row[no]==='number' && (!Number.isSafeInteger(row[no]) || row[no]<0 || employeeNo.length>15))
      throw new Error(prefix+'工号可能失真，请改为文本格式后重填')
    const old=entries.get(employeeNo)
    if(old&&(old.employeeName!==employeeName||(department&&old.department&&old.department!==department)))
      throw new Error(prefix+'工号对应的姓名或部门不一致，请核对')
    entries.set(employeeNo,{employeeName,employeeNo,department:department||old?.department||''})
    count++
  })
  if(entries.size<1||entries.size>1000)throw new Error('每次请导入 1 至 1000 名员工')
  return {rows:[...entries.values()],duplicates:count-entries.size}
}

export function normalizePhone(value){
  return cell(value).normalize('NFKC').replace(/[\s-]/g,'').replace(/^(\+86|0086)/,'')
}
const compactRegion=value=>single(value).replace(/[\s/／,，]+/g,'')
export function mailingAddress(draft){
  const recipient=single(draft.recipient)
  const phone=normalizePhone(draft.phone)
  const region=single(draft.region), address=single(draft.address)
  if(!recipient || recipient.length>60)throw new Error('请填写收件人姓名')
  if(!/^1[3-9]\d{9}$/.test(phone))throw new Error('请填写正确的 11 位手机号')
  if(compactRegion(region).length<2 || region.length>100)throw new Error('请填写省、市、区或县')
  if(address.length<2 || address.length>200 || /[@＠]/.test(address+region) || compactRegion(region)===compactRegion(address))throw new Error('请填写街道、楼栋和门牌等详细地址')
  return {recipient,phone,region,address}
}

// People sometimes paste the full address into the second field. Only remove a complete region prefix.
export function shippingAddress(row){
  const region=compactRegion(row.region), address=single(row.address)
  let matched=0, cursor=0
  while(cursor<address.length && matched<region.length){
    const char=address[cursor++]
    if(/[\s/／,，]/.test(char))continue
    if(char!==region[matched])return region+address
    matched++
  }
  return region+(matched===region.length?address.slice(cursor).replace(/^[\s/／,，]+/,''):address)
}

// Plain text in one cell, shared with the clipboard button. No formula, line break or staff identifier.
export function jdShippingText(row){
  return [single(row.recipient),single(row.phone),shippingAddress(row)].join(' ')
}
export function shippingRow(row){
  return [row.employee_name,row.employee_no,row.department,row.recipient,row.phone,row.region,
    row.address,when(row.submitted_at),jdShippingText(row)]
}
