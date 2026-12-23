import { departmentAliases,departmentColumns,departmentLabel } from '../department.js'
import { kinds,when } from '../domain.js'
import { download } from './client.js'
export const inventoryColumns=['物品名称','物品编码','分类','单位','存放位置','期初数量','预警值','可作奖品','备注']
export const winnerColumns=[...departmentColumns,'奖品名称','数量']
export const cardColumns=['姓名','工号','卡号','卡密']

export async function exportBook(name,header,rows) {
  const write=(await import('write-excel-file/browser')).default
  const data=[header.map(v=>({value:v,fontWeight:'bold',backgroundColor:'#EDF1F6'})),...rows]
  const blob=await write(data,{worker:false,columns:header.map((value,n)=>({
    width:Math.min(54,Math.max(14,...rows.slice(0,200).map(row=>String(row[n]??'').length*1.65),value.length*2+6))
  }))}).toBlob()
  download(blob,name+'.xlsx')
}
export async function readBook(file,required,limit=1000) {
  if(!file.name.toLowerCase().endsWith('.xlsx') || file.size>5242880) throw new Error('请选择不超过 5 MB 的 .xlsx 文件')
  const { readSheet }=await import('read-excel-file/browser')
  const [head,...data]=await readSheet(file,{worker:false})
  const keys=(head || []).map(x=>String(x??'').trim())
  if (!keys.includes('奖品名称') && keys.includes('奖品')) keys[keys.indexOf('奖品')]='奖品名称'
  // Normalize legacy headers before checking for duplicate columns.
  if(required.includes('工号') && !required.includes('卡号')){
    keys.forEach((key,i)=>{ if(departmentAliases.includes(key)) keys[i]=departmentLabel })
  }
  const missing=required.filter(x=>!keys.includes(x))
  if(missing.length) throw new Error('缺少表头 '+missing.join('、'))
  if(keys.some((k,n)=>k && keys.indexOf(k)!==n)) throw new Error('表头不能重复')
  const rows=data.filter(row=>row.some(v=>v!==null && v!==''))
  if(rows.length<1 || rows.length>limit) throw new Error('请填写 1 至 '+limit+' 行数据')
  return rows.map(row=>Object.fromEntries(keys.map((k,n)=>[k,String(row[n]??'').trim()])))
}
export function stockRows(rows) {
  return rows.map((row,index)=>{
    const forPrize=row['可作奖品'] || '否'
    if(!row['物品名称'] || !['是','否'].includes(forPrize)) throw new Error('第 '+(index+2)+' 行请填写物品名称，可作奖品填“是”或“否”')
    for (const key of ['期初数量','预警值']) if(!/^\d{1,9}$/.test(row[key]||'0')) throw new Error('第 '+(index+2)+' 行'+key+'必须为非负整数')
    return { name:row['物品名称'],sku:row['物品编码'] || '',unit:row['单位']||'件',category:row['分类']||'',
      location:row['存放位置']||'',opening:Number(row['期初数量']||0),threshold:Number(row['预警值']||0),
      for_prize:forPrize==='是',note:row['备注']||'' }
  })
}
export function exportInventory(rows) {
  return exportBook('物品库存',['物品名称','物品编码','分类','单位','存放位置','实存','预留合计','活动预留','申领预留','可用','预警值','可作奖品','状态','备注'],
    rows.map(i=>[i.name,i.sku,i.category,i.unit,i.location,i.on_hand,i.reserved,i.reserved-(i.shop_reserved||0),i.shop_reserved||0,i.available,i.threshold,i.for_prize?'是':'否',i.active?'在用':'停用',i.note]))
}
export function exportLedger(rows) {
  return exportBook('出入库流水',['流水号','时间','物品名称','物品编码','类型','实存变化','预留变化','实存结余','预留结余','可用结余','单位','来源或去向','活动','中奖记录编号','申领单号','操作人','备注','冲正原单','已被冲正'],
    rows.map(m=>[String(m.id),when(m.created_at),m.item_name,m.sku,kinds[m.kind],m.delta,m.reserved_delta,m.balance,m.held,m.balance-m.held,
      m.unit,m.party,m.activity_name||'',m.record_id||'',m.shop_request_id||'',m.actor,m.note,m.reverses||'',m.reversed_by||'']))
}
