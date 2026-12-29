import { productName, partsOf } from '../products.js'
import { departmentAliases,departmentColumns,departmentLabel } from '../department.js'
import { kinds,when } from '../domain.js'
import { download } from './client.js'
export const inventoryColumns=['物品名称','规格','颜色','尺码','分类','期初数量','可作奖品','备注']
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
  const lines=new Map(data.map((row,i)=>[row,i+2]))
  const rows=data.filter(row=>row.some(v=>v!==null && v!==''))
  if(rows.length<1 || rows.length>limit) throw new Error('请填写 1 至 '+limit+' 行数据')
  return rows.map(row=>Object.defineProperty(Object.fromEntries(keys.map((k,n)=>[k,String(row[n]??'').trim()])),
    'sourceLine',{value:lines.get(row)}))
}
export function stockRows(rows) {
  return rows.map((row,index)=>{
    const forPrize=row['可作奖品'] || '否'
    if(!row['物品名称'] || !['是','否'].includes(forPrize)) throw new Error('第 '+(index+2)+' 行请填写物品名称，可作奖品填“是”或“否”')
    const opening=row['期初数量']||'0'
    if(!/^\d{1,9}$/.test(opening)||Number(opening)>100000000) throw new Error('第 '+(index+2)+' 行期初数量必须为 0 到 1 亿之间的整数')
    const name=productName({name:row['物品名称'],spec:row['规格'],color:row['颜色'],size:row['尺码']})
    if(name.length>100)throw new Error('第 '+(index+2)+' 行名称和规格合计超过 100 字')
    return { name,category:row['分类']||'',opening:Number(opening),
      for_prize:forPrize==='是',note:row['备注']||'' }
  })
}
export function exportInventory(rows) {
  return exportBook('物品库存',['物品名称','分类','实存','预留合计','活动预留','申领预留','可用','可作奖品','状态','备注','主商品','规格','颜色','尺码'],
    rows.map(i=>{const p=partsOf(i);return [i.name,i.category,i.on_hand,i.reserved,i.reserved-(i.shop_reserved||0),i.shop_reserved||0,i.available,i.for_prize?'是':'否',i.active?'在用':'停用',i.note,p.title,p.spec,p.color,p.size]}))
}
export function exportLedger(rows) {
  return exportBook('出入库流水',['流水号','时间','物品名称','类型','实存变化','预留变化','实存结余','预留结余','可用结余','来源或去向','活动','中奖记录编号','申领单号','操作人','备注','冲正原单','已被冲正'],
    rows.map(m=>[String(m.id),when(m.created_at),m.item_name,kinds[m.kind],m.delta,m.reserved_delta,m.balance,m.held,m.balance-m.held,
      m.party,m.activity_name||'',m.record_id||'',m.shop_request_id||'',m.actor,m.note,m.reverses||'',m.reversed_by||'']))
}
