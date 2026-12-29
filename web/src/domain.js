import { matchesShop } from './shop.js'
export const kinds = {
  OPENING:'期初入库', PURCHASE:'采购入库', RETURN:'退回入库', OTHER_IN:'其他入库',
  USE:'内部领用', GIFT:'对外赠送', SALE:'销售出库', DAMAGE:'报损出库', OTHER_OUT:'其他出库',
  COUNT:'库存盘点', RESERVE:'活动预留', RELEASE:'释放预留', SHOP_HOLD:'申领预留', SHOP_RELEASE:'撤销申领', SHOP_ISSUE:'申领出库', CLAIM:'奖品核销', REVERSE:'冲正'
}
export const inbound = ['PURCHASE','RETURN','OTHER_IN']
export const outbound = ['USE','GIFT','SALE','DAMAGE','OTHER_OUT']
export const roleName = {SUPER_ADMIN:'超级管理员',ADMIN:'次级管理员',STAFF:'工作人员'}
export const stateName = {ACTIVE:'进行中',NOT_STARTED:'未开始',ENDED:'已结束'}
export const fmt = v => Number(v || 0).toLocaleString('zh-CN')
export const signed = n => n>0 ? '+' + fmt(n) : fmt(n)
export const isUnavailable = i => i.active && i.available===0
export const canReverse = m => !m.reversed_by && m.delta !== 0 && !['CLAIM','REVERSE','RESERVE','RELEASE','SHOP_HOLD','SHOP_RELEASE','SHOP_ISSUE'].includes(m.kind)
export const tone = m => m.delta>0 ? 'plus' : m.delta<0 ? 'minus' : 'hold'
export const deltaText = m => m.delta===0 && m.reserved_delta ? '预留 ' + signed(m.reserved_delta) : signed(m.delta)
export function when(value) {
  if (!value) return '—'
  if (!String(value).includes('T')) return String(value)
  return new Date(value).toLocaleString('sv-SE',{timeZone:'Asia/Shanghai'})
}
export const emptyOverview = () => ({items:[],trend:[],recent:[],cards:{total:0,viewed:0},events:0,waiting:0,waiting_people:0,waiting_quantity:0})
export function filterItems(items, {text='',category='',mode=''}) {
  const word = text.trim().toLowerCase()
  return items.filter(i => (mode==='inactive' ? !i.active : i.active)
    && (!category || i.category===category)
    && (mode!=='private' || !!i.private_owner_id) && (mode!=='shared' || !i.private_owner_id)
    && (mode!=='empty' || isUnavailable(i)) && (mode!=='prizes' || i.for_prize)
    && (mode!=='regular' || !i.for_prize) && (mode!=='reserved' || i.reserved>0)
    && (matchesShop({...i,shop_category:''},word)||String(i.note||'').toLowerCase().includes(word)))
}
export function projectBalance(item,mode,quantity) {
  const onHand=mode==='COUNT' ? quantity : item.on_hand + (mode==='IN' ? quantity : -quantity)
  return {onHand,available:onHand-item.reserved}
}
// Explicit links carry their type. Bare codes must be classified by the staff API.
export function scanPath(raw) {
  const value=String(raw).trim().split('#').at(-1).split('?')[0].replace(/\/$/,'')
  const match=value.match(/(?:^|\/)(batch|batches|claim|ticket)\/([a-f0-9]{48})$/i)
  if (!match) return ''
  return '/staff/' + (match[1].toLowerCase().startsWith('batch') ? 'batch/' : 'claim/') + match[2].toLowerCase()
}
export async function resolveScan(raw,lookup) {
  const value=String(raw).trim()
  if (!/^[a-f0-9]{48}$/i.test(value)) return scanPath(value)
  const token=value.toLowerCase()
  const {kind}=await lookup(token)
  if(kind!=='batch' && kind!=='claim') throw new Error('未识别凭证类型，请使用完整链接或二维码')
  return '/staff/'+kind+'/'+token
}
