// Keep the existing, unique full inventory name as the interchange format.
// Only the display layer groups records. Never use a product key to post stock.
export const axes = [['spec','规格'],['color','颜色'],['size','尺码']]
export const sizes = ['XXS','XS','S','M','L','XL','2XL','3XL','4XL','5XL','6XL','7XL','8XL']
export const alias = s => /^X{2,8}L$/.test(s) ? (s.length-1)+'XL' : s
const canon = s => String(s||'').normalize('NFKC').trim().toUpperCase()
const colorWord = /^(?:[\p{Script=Han}]{1,8}色|黑|白|红|粉|蓝|紫|橙|绿|黄|灰|棕|米白|藏青|宝蓝|卡其|鹅黄|玫红|天蓝|深蓝|浅蓝|墨绿|香槟金)$/u
const sizeWord = s => sizes.includes(alias(canon(s).replace(/码$/,'')))
const field = (label,v,explicit=false) => v ? '（'+(explicit?label+'：':'')+v+'）' : ''

export function productName({name,spec='',color='',size=''}) {
  spec=spec.trim(); color=color.trim(); size=size.trim()
  return name.trim()+field('规格',spec,colorWord.test(spec)||sizeWord(spec)||/[·、\s-]/.test(spec))
    +field('颜色',color,!colorWord.test(color))+field('尺码',size,!sizeWord(size))
}

export function partsOf({name}) {
  let title=name.trim(), color='', size=''
  const chunks=[], spec=[]
  for(let m; (m=title.match(/[（(]([^（）()]+)[）)]$/)) && m.index>0;){
    chunks.unshift(m[1].trim())
    title=title.slice(0,m.index).trim()
  }
  // Existing figurines use a series name and a character suffix.
  const series=title.match(/^(.+系列摆件)[-－](.+)$/)
  if(series){ title=series[1];spec.push(series[2]) }
  for(const chunk of chunks){
    const tag=chunk.match(/^(规格|颜色|尺码)[：:](.+)$/)
    if(tag){
      if(tag[1]==='颜色')color=tag[2]
      else if(tag[1]==='尺码')size=tag[2]
      else spec.push(tag[2])
      continue
    }
    for(const token of chunk.split(/[\s·、,，\-－]+/).filter(Boolean)){
      if(!size&&sizeWord(token))size=alias(canon(token).replace(/码$/,''))
      else if(!color&&colorWord.test(token))color=token
      else spec.push(token)
    }
  }
  return {title,spec:spec.join(' '),color,size}
}

export function groupProducts(items, category='category'){
  const groups=new Map()
  for(const item of items){
    const p=partsOf(item)
    const key=JSON.stringify([canon(p.title),item.unit,item[category],item.private_owner_id??null])
    if(!groups.has(key))groups.set(key,{key,title:p.title,unit:item.unit,category:item[category],variants:[],image_key:null,
      on_hand:0,reserved:0,available:0,shop_reserved:0,listed:0})
    const g=groups.get(key)
    g.image_key ||= item.image_key
    for(const k of ['on_hand','reserved','available','shop_reserved'])g[k]+=item[k]??0
    if(item.shop_listed)g.listed++
    g.variants.push({...item,...p})
  }
  for(const g of groups.values()){
    const rank=s=>sizes.includes(s)?sizes.indexOf(s):sizes.length
    g.variants.sort((a,b)=>a.spec.localeCompare(b.spec,'zh-CN',{numeric:true})||a.color.localeCompare(b.color,'zh-CN')
      ||rank(a.size)-rank(b.size)||a.size.localeCompare(b.size,'zh-CN',{numeric:true}))
    // Some legacy names encode the same options differently. Keep each ID reachable.
    const seen=new Set()
    for(const v of g.variants){
      const key=JSON.stringify([v.spec,v.color,v.size])
      if(seen.has(key))v.spec=v.name+' #'+v.id
      seen.add(key)
    }
    g.axes=axes.filter(([k])=>g.variants.some(v=>v[k]))
    g.summary=g.axes.map(([k])=>{
      const values=new Set(g.variants.map(v=>v[k]).filter(Boolean))
      if(values.size===1)return [...values][0]
      return values.size+({spec:' 款',color:' 色',size:' 个尺码'})[k]
    }).join(' · ')
  }
  return [...groups.values()]
}

export const labelOf = v => [v.spec,v.color,v.size].filter(Boolean).join(' · ')||'标准款'
export function matching(variants,picks) {
  return variants.filter(v=>axes.every(([k])=>picks[k]==null||v[k]===picks[k]))
}
// Rebuild only the downstream choices. Never silently substitute a different SKU.
export function choices(group,picks) {
  let pool=group.variants
  return group.axes.map(([k,label])=>{
    const choices=new Map()
    for(const v of pool){
      if(!choices.has(v[k]))choices.set(v[k],[])
      choices.get(v[k]).push(v)
    }
    if(picks[k]!=null)pool=pool.filter(v=>v[k]===picks[k])
    return {k,label,options:[...choices].map(([value,rows])=>({value,rows}))}
  })
}

export function pickOptions(group,previous={},key,value) {
  const result={}
  let pool=group.variants, reset=false
  for(const [axis] of group.axes){
    if(axis===key)reset=true
    const requested=axis===key?value:reset?null:previous[axis]
    const values=new Set(pool.map(v=>v[axis]))
    if(requested!=null&&values.has(requested))result[axis]=requested
    else if(values.size===1)result[axis]=pool[0][axis]
    if(result[axis]!=null)pool=pool.filter(v=>v[axis]===result[axis])
  }
  return result
}

// Compare legacy combined suffixes and separately entered fields consistently.
export function variantKey(name){
  const {title,spec,color,size}=partsOf({name})
  return JSON.stringify([title,spec,color,size].map(v=>canon(v).replace(/\s+/g,'')))
}
