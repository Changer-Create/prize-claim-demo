import { groupProducts, sizes, alias, partsOf } from './products.js'
export const shopCategories = ['立小麒','文化衫','联名周边','其他']
export const shopStates = {
  PENDING:'待审批', APPROVED:'待发放', ISSUED:'已发放', REJECTED:'未通过', CANCELLED:'已撤销'
}
export const receiptKey = 'creative_shop_receipts_v1'
export const receiptPattern = /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
export function newReceipt(){
  if(crypto.randomUUID)return crypto.randomUUID()
  const bytes=crypto.getRandomValues(new Uint8Array(16))
  bytes[6]=(bytes[6]&15)|64
  bytes[8]=(bytes[8]&63)|128
  const h=Array.from(bytes,n=>n.toString(16).padStart(2,'0')).join('')
  return [h.slice(0,8),h.slice(8,12),h.slice(12,16),h.slice(16,20),h.slice(20)].join('-')
}
export function receipts(data) {
  try {
    const list=JSON.parse(data)
    if (Array.isArray(list)) return [...new Set(list.filter(x => typeof x==='string' && receiptPattern.test(x)))].slice(0,100)
  } catch { /* no history on this browser */ }
  return []
}
export const mayApply = item => Boolean(item?.enabled && item.available>0)
export const buttonLabel = item => !item?.enabled ? '暂不开放' : item.available>0 ? '申领' : '已领完'

const normalize = s => String(s??'').normalize('NFKC').trim().toUpperCase()
export const sizeOf=item=>partsOf(item).size
export function matchesShop(item,keyword) {
  const words=normalize(keyword).split(/[\s,，、]+/).filter(Boolean)
  if (!words.length) return true
  const name=normalize(item.name)
  const haystack=(name+' '+normalize(item.category)+' '+normalize(item.shop_category)).replace(/[\s()·\-_*]+/g,'')
  return words.every(word=>{
    const term=alias(word.replace(/^\((.+)\)$/,'$1').replace(/码$/,''))
    if(sizes.includes(term))return sizeOf(item)===term
    if(sizeOf(item)){
      // Compact clothing queries such as 女蓝XL, 蓝色女款L or 红色XXL.
      const match=term.match(/^(.*?)(XXS|XS|S|M|L|X{1,6}L|[2-6]XL)?$/)
      if(match && /[男女红蓝粉白黑黄]/.test(match[1])){
        const prefix=match[1].replace(/款|色/g,'')
        if(/^[男女红蓝粉白黑鹅黄]+$/.test(prefix)){
          return (!match[2]||sizeOf(item)===alias(match[2])) && [...prefix].every(c=>(partsOf(item).spec+partsOf(item).color).includes(c))
        }
      }
    }
    return haystack.includes(word.replace(/[\s()·\-_*]+/g,''))
  })
}

// Mirror the public catalog projection and ordering without reading the share token.
export function previewCatalog(items) {
  return items.filter(i=>!i.private_owner_id&&i.active&&i.shop_listed)
    .sort((a,b)=>Number(b.shop_enabled&&b.available>0)-Number(a.shop_enabled&&a.available>0)
      || a.shop_order-b.shop_order || a.id-b.id)
    .map(i=>({id:i.id,name:i.name,unit:i.unit,category:i.shop_category,
      image_key:i.image_key,...(i.extra_images?.length?{extra_images:i.extra_images}:{}),available:i.available,enabled:i.shop_enabled}))
}

export function categoriesFor(items) {
  const categories=[...new Set(items.map(i=>i.category).filter(Boolean))]
  return [...new Set([...shopCategories.filter(c=>categories.includes(c)),...categories])]
}

export function cardsFor(items,{category='',keyword='',onlyAvailable=false}={}) {
  const visible=items.filter(item=>!item.private_owner_id && (!category||item.category===category)
    && (!onlyAvailable||mayApply(item)) && matchesShop(item,keyword))
  return groupProducts(visible).map(group=>{
    const enabled=group.variants.filter(v=>v.enabled)
    return {...group,enabled:enabled.length>0,total:group.available,
      available:enabled.length?enabled.reduce((sum,v)=>sum+v.available,0):group.available}
  })
}
