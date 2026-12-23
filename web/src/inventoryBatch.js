import { inbound, outbound, projectBalance } from './domain.js'
import { completeName } from './recognizeInventory.js'

export const maxLines=1000

// Keep examples compatible with the selected movement so copying one cannot switch the type.
const examples={
  NEW:'蓝色保温杯 20 个',
  PURCHASE:'印刷厂送来帆布袋20个',
  RETURN:'文化组退回帆布袋5个',
  OTHER_IN:'文化组送来冰箱贴30枚',
  USE:'文化组领用帆布袋2个',
  GIFT:'赠送给客户 帆布袋2个',
  SALE:'冰箱贴3枚，备注义卖',
  DAMAGE:'帆布袋1个，备注破损',
  OTHER_OUT:'帆布袋2个，用于年会'
}

export function inventoryPrompt(mode,kind){
  const guide=mode==='NEW'?'写明品名、期初数量和单位':
    mode==='IN'?'品名、数量、单位、来源或备注':'品名、数量、单位、去向或备注'
  return guide+'\n例如　'+examples[mode==='NEW'?'NEW':kind]
}

const valid=(v,min=0)=>Number.isSafeInteger(v)&&v>=min&&v<=100000000
const norm=s=>s.trim().normalize('NFKC').toLowerCase()
const labelKey=s=>norm(s).replace(/[()\s·]/g,'')
export function newLine(mode,init={}){
  const row={
    name:'',spec:'',sku:'',category:'',unit:mode==='NEW'?'件':'',location:'',threshold:0,for_prize:false,
    quantity:mode==='NEW'?0:undefined,itemId:undefined,party:'',note:'',raw:'',warnings:[],candidates:[],
    ...init
  }
  if(mode==='NEW'&&!row.unit)row.unit='件'
  return row
}
export function isBlank(row,mode){
  return !row.raw&&!row.itemId&&!row.name&&!row.spec&&!row.sku&&!row.category&&!row.location&&!row.note&&!row.party&&
    !row.for_prize&&!row.threshold&&(mode==='NEW'?row.unit==='件'&&row.quantity===0:row.quantity==null)
}

export function checkBatch({mode,rows,items,kind,party='',note=''}){
  const create=mode==='NEW'
  const index=new Map(items.map(i=>[i.id,i]))
  const names=new Set(items.map(i=>labelKey(i.name)))
  const codes=new Set(items.map(i=>norm(i.sku)))
  const seen=new Set(),usedCodes=new Set(),totals=new Map()
  const lines=rows.map((row,n)=>{
    const errors=[]
    let extraInvalid=false
    function extraError(message){
      extraInvalid=true
      errors.push(message)
    }
    const quantity=row.quantity
    const item=index.get(row.itemId)
    let body,after
    if(!valid(quantity,create?0:1))errors.push(row.warnings[0]||('请填写'+(create?'非负':'正')+'整数数量，上限 1 亿'))
    if(create){
      const name=completeName(row),sku=row.sku.trim().toUpperCase(),key=labelKey(name)
      if(!row.name.trim()||name.length>100||/[\u0000-\u001f]/.test(name))errors.push('请填写物品名称，含规格最多 100 字')
      else if(names.has(key))errors.push('已有同名物品，请登记入库或区分规格')
      else if(seen.has(key))errors.push('本批名称与规格重复，请合并数量')
      if(key)seen.add(key)
      if(sku){
        if(!/^[A-Z0-9][A-Z0-9._-]{0,39}$/.test(sku))extraError('请检查物品编码格式')
        else if(codes.has(norm(sku))||usedCodes.has(sku))extraError('编码已存在或本批重复')
        usedCodes.add(sku)
      }
      if(!row.unit.trim()||row.unit.trim().length>12)errors.push('请填写单位，最多 12 字')
      if(!valid(row.threshold))extraError('预警值需为 0 到 1 亿之间的整数')
      if(row.category.trim().length>50||row.location.trim().length>100)extraError('分类最多 50 字，库位最多 100 字')
      body={name,sku,category:row.category.trim(),unit:row.unit.trim(),location:row.location.trim(),opening:quantity,
        threshold:row.threshold,for_prize:row.for_prize,note:row.note.trim()}
    }else{
      if(!item?.active)errors.push(row.candidates.length>1?'有多个匹配项，请选择具体款式':row.raw?'未匹配到在用物品，请选择':'请选择物品')
      else{
        if(seen.has(item.id))errors.push('本批已选过此物品，请合并数量')
        seen.add(item.id)
        if(row.unit&&row.unit!==item.unit&&!row.unitConfirmed)errors.push('原文单位与库存单位不同，请核实数量')
        if(valid(quantity,1)){
          after=projectBalance(item,mode,quantity)
          if(after.available<0)errors.push('可用库存不足，不能动用活动预留')
          if(after.onHand>1000000000)errors.push('入库后实存超过 10 亿')
        }
      }
      body={itemId:row.itemId,quantity,revision:item?.revision,party:row.party.trim()||party.trim(),note:row.note.trim()||note.trim()}
      if(!body.party&&!body.note)errors.push('请填写'+(mode==='IN'?'来源':'去向')+'或备注')
      if(body.party.length>120)extraError('来源或去向最多 120 字')
    }
    if(body.note.length>500)extraError('备注最多 500 字')
    const unit=create?body.unit:item?.unit
    if(valid(quantity)&&unit)totals.set(unit,(totals.get(unit)||0)+quantity)
    return {number:n+1,row,item,body,after,errors,extraInvalid}
  })
  const error=(!rows.length||rows.length>maxLines)?'每批可登记 1 至 '+maxLines+' 种物品':
    !create&&!(mode==='IN'?inbound:mode==='OUT'?outbound:[]).includes(kind)?'请检查出入库类型':''
  const invalid=lines.filter(i=>i.errors.length)
  return {lines,invalid,error,summary:[...totals].map(([u,q])=>q+' '+u).join('、'),
    payload:create?{rows:lines.map(i=>i.body)}:{direction:mode,kind,rows:lines.map(i=>i.body)}}
}
