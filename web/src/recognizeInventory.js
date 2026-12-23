// Parse only into editable drafts. No network request, write or unit conversion.
const digits='零一二三四五六七八九'
const scale={十:10,百:100,千:1000,万:10000}
const number='(?:[+-]?\\d+(?:\\.\\d+)?|[零〇一二两三四五六七八九十百千万]+)'
const unitPattern='个|件|只(?!松鼠)|枚|张|套|本|袋|包|箱|盒|瓶|支|条|把|双|对|份|根|卷|台|组|副|桶|罐|块|颗|面|顶|粒|盘|片|捆|打|提|束|匹|盏|辆|册|封|幅|串|盆|枝|筒|床|板|垛|沓'
const amount=new RegExp('(?<![\\d.负])('+number+')\\s*('+unitPattern+')(?!装|号|架|层|区|柜|位|库|[米克])','gu')
const limit=new RegExp('(?:设置|设定)?(?:库存)?(?:低库存预警值?|预警(?:值|线|数量)?|警戒线|安全库存|库存下限|低于|少于)\\s*(?:[:=]|设为|为|是)?\\s*('+number+')\\s*(?:'+unitPattern+')?(?:时)?(?:提醒|预警)?','gu')
const locationLabel='(?:存放位置|存放地点|仓库位置|库存位置|库位|库房位置|货位|位置|(?:存放|放入|存入|放置|放|摆放|存到)(?:到|在|于)?|位于)'
const tags='(?:货品名称|物品名称|名称|品名|物品编码|编号|编码|货号|SKU|类别|分类|规格型号|规格|型号|颜色|尺码|(?:期初)?数量|期初|单位|库位|位置|存放位置|预警值?|备注|供应商|供应方|来源|领用人|去向|用途|可作奖品)'
const labelled=new RegExp('('+tags+')\\s*[:=]\\s*','gi')
const color='(?:藏青|浅蓝|深蓝|天蓝|浅绿|墨绿|深灰|浅灰|米白|米黄|鹅黄|橘红|玫红|酒红|宝蓝|卡其|奶白|彩虹|香槟|透明|黑|白|蓝|绿|红|粉|黄|紫|金|银|灰|橙|棕|青|橘|彩)色'
const size='(?<![a-zA-Z0-9])(?:[2-9]XL|X{1,4}[LS]|XS|S|M|L|均码|大码|中码|小码|加大号|大号|中号|小号|迷你款|标准款)(?![a-zA-Z0-9])(?:码)?'
const measure='\\d+(?:\\.\\d+)?\\s*(?:ml|mL|kg|cm|mm|mg|毫升|升|毫克|千克|厘米|毫米|公斤|克|斤|寸|英寸|米|oz|L|g|m)(?![a-z])'
const dimensions='\\d+(?:\\.\\d+)?(?:cm|mm|米|厘米|毫米)?(?:\\s*[*x×]\\s*\\d+(?:\\.\\d+)?(?:cm|mm|米|厘米|毫米)?){1,2}'
const specs=new RegExp([dimensions,measure,color,'男款|女款|儿童款|中性款|男式|女式|星空款|基础款|经典款|限定款|升级款|普通款|定制款',size].join('|'),'gi')
const address='(?:[A-Za-z]\\d*(?:[-‐–]\\d+){0,3}|[\\d一二三四五六七八九十]+号?)(?:区|库房|仓库|仓|号柜|号架|柜|货架|架|层|排|库|格)'
const slot=new RegExp('(?:[一二三四五六七八九十\\d]+楼)?(?:'+address+')(?:\\s*(?:第?'+address+'|[a-z]\\d+(?:-\\d+)*|\\d+号位))*','i')
const cleanup=s=>s.replace(/^[,、\s:;。!！+，。]+|[,、\s:;。!！+，。]+$/g,'').replace(/\s+/g,' ').trim()
const cleanList=s=>s.split(/\n/).map(cleanup).filter(Boolean).join('\n')
const splitNames=s=>s.split(/(?:、|以及|还有|另外|和|及|加上|\s*\+\s*)/).map(cleanup).filter(Boolean)
const labels={名称:'name',品名:'name',物品名称:'name',货品名称:'name',物品编码:'sku',编号:'sku',编码:'sku',货号:'sku',SKU:'sku',分类:'category',类别:'category',规格:'spec',规格型号:'spec',型号:'spec',颜色:'spec',尺码:'spec',库位:'location',位置:'location',存放位置:'location',单位:'unit',备注:'note',用途:'note',去向:'party',来源:'party',领用人:'party',供应商:'party',供应方:'party'}
export function parseWhole(value){
  const s=String(value??'').normalize('NFKC').replaceAll('两','二').replaceAll('〇','零').trim()
  if(/^\d+$/.test(s))return Number(s)
  if(!/^[零一二三四五六七八九十百千万]+$/.test(s))return undefined
  if(!/[十百千万]/.test(s))return s.length===1?digits.indexOf(s):undefined
  const tenThousand=s.split('万')
  if(tenThousand.length>2)return undefined
  if(tenThousand.length===2){
    const [a,b]=tenThousand
    if(!a||/^[一二三四五六七八九]$/.test(b))return undefined
    const n=parseWhole(a)*10000+(b?parseWhole(b):0)
    return Number.isSafeInteger(n)?n:undefined
  }
  let n=0,last=10000,digit=0
  for (const c of s){
    if(!scale[c]){
      if(digit)return undefined
      digit=digits.indexOf(c)
    }else{
      if(scale[c]>=last || (!digit && !(c==='十'&&!n)))return undefined
      n+=(digit||1)*scale[c]
      last=scale[c]
      digit=0
    }
  }
  if(digit&&last>10&&!s.endsWith('零'+digits[digit]))return undefined
  return n+digit
}

function removeFields(str,fields){
  // Tags delimit free text such as a warehouse name containing spaces.
  const tagged=[...str.matchAll(labelled)]
  for(let i=tagged.length-1;i>=0;i--){
    const match=tagged[i], key=labels[match[1].toUpperCase()]
    if(!key)continue
    const start=match.index+match[0].length
    let end=str.slice(start).search(/[,;、。\n]/)
    end=end<0?str.length:start+end
    const next=tagged[i+1]?.index
    if(next!=null)end=Math.min(end,next)
    const value=str.slice(start,end).trim()
    if(!value)continue
    if(['name','spec','location','sku'].includes(key)&&value.match(amount))continue
    fields[key]=key==='spec'?[value,fields.spec].filter(Boolean).join(' '):value
    str=str.slice(0,match.index)+' '.repeat(end-match.index)+str.slice(end)
  }
  return str
}

function parts(str){
  const data={}
  let s=removeFields(str,data)
  function pull(re,key,transform=x=>x){
    s=s.replace(re,(_,v)=>{data[key]=transform(v.trim());return ' '})
  }
  pull(/(?:备注|说明|用途|用于)\s*[:=]?\s*([^,;。]+)/,'note')
  pull(limit,'threshold',parseWhole)
  pull(/(?:物品编码|编号|货号|编码|SKU)\s*[:=]?\s*([A-Z0-9][A-Z0-9._-]*)/i,'sku',v=>v.toUpperCase())
  pull(/(?:分类|类别)(?:为|是)?\s*[:=]?\s*([^,;、\s]+)/,'category')
  pull(/(?:计量)?单位\s*[:=]?\s*([^,;、\s]+)/,'unit')
  pull(/(非奖品|不可作奖品|不作为奖品|不做奖品|仅日常使用|仅自用|可作奖品\s*[:=]?\s*否|可作奖品\s*[:=]?\s*是|可以作为奖品|可作为奖品|可作奖品|作为奖品|用作奖品|做奖品)/,'for_prize',v=>!/^[非不仅]|否$/.test(v))
  pull(/(?:去向|领用人|供应方|供应商|来源)\s*[:=]?\s*([^,;、\s]+)/,'party')
  s=s.replace(/(?:期初数量|数量|期初|库存数量)\s*(?:[:=]|为|是)?\s*([零〇一二两三四五六七八九十百千万]+)(?=[,\s]|$)/g,
    (label,n)=>parseWhole(n)==null?label:' '+parseWhole(n)+' ')
  s=s.replace(/(?:物品名称|货品名称|品名|名称|期初数量|初始库存|期初库存|库存数量|数量|期初)\s*(?:[:=]|为|是)?\s*/g,' ')
  // Mark a simple shelf code as a location only when labelled or clearly a shelf.
  const marker=new RegExp(locationLabel+'\\s*(?:[:=]|为|是)?\\s*([^,;、。]+)','i').exec(s)
  if(marker){
    const text=marker[1].trim()
    const where=slot.exec(text)
    const code=where?.index===0?where[0]:text.match(/^[a-z]-?\d+(?:-\d+)*(?![a-z0-9])/i)?.[0]
    const value=code?code+(text.slice(code.length).match(/^(?:左边|右边|旁边|里面|外侧|内侧|中间|顶部|底部|靠窗)/)?.[0]||''):text.split(/\s/)[0]
    data.location=value
    const tail=s.slice(marker.index+marker[0].indexOf(marker[1])+value.length)
    s=s.slice(0,marker.index)+' '+tail.replace(/^(?:位置|库位)(?=[,\s]|$)/,'')
  }else if(!data.location){
    const hit=slot.exec(s)
    if(hit){data.location=hit[0];s=s.replace(hit[0],' ')}
    else if(s.match(amount)){
      // Codes following a quantity are commonly written as the last column.
      s=s.replace(/\s+([A-Z]-?\d{1,4}(?:-\d+){0,2})\s*$/i,(_,v)=>{data.location=v;return ' '})
    }
  }
  s=s.replace(/(?:规格型号|型号|规格|颜色|尺码)(?:是|为)?\s*[:=]?\s*/g,' ')
  return {s:cleanup(s),data}
}

// Keep explicit recipients on their own rows when a sentence names several.
function markParties(s){
  const recipient=/(^|[,;、\n])\s*(?:给|发给|送给|从)?([^,;。:、\n\d]{0,35}?(?:部门|中心|公司|小组|团队|办公室|组|部))\s*(?:领用了?|领取了?|领走了?|领了?|归还了?|退回了?|送来|发来|到货)/g
  const suffix=/(?:发给|交给|送给|赠送给|给)\s*([^,;。:、\n\s\d]{0,36}?(?:部|中心|公司|小组|团队|办公室|组))(?=[,;、\n]|$)/g
  if([...s.matchAll(recipient)].length>1){
    return s.replace(recipient,(_,sep,v)=>(sep?';':'')+'去向:'+v+',')
  }
  if([...s.matchAll(suffix)].length>1){
    return s.replace(suffix,(_,v)=>',去向:'+v)
  }
  return s.replace(recipient,m=>m.endsWith('领')?m+'了':m)
}

const actionPatterns=[
  ['RETURN',/退回入库|退回来|退还|退回|归还|返库/],['PURCHASE',/采购入库|采购|进货|买入|购入|到货/],
  ['DAMAGE',/报损出库|报损|损坏/],['SALE',/销售出库|售出|卖出/],
  ['GIFT',/对外赠送|赠送给|赠送|送给/],['USE',/内部领用|领用了?|领取|领走|领了|发给|发放/],
  ['OTHER_IN',/其他入库/],['OTHER_OUT',/其他出库/]
]
function context(input,mode){
  let s=input.replace(/^(?:今天|刚刚|刚才|本次|麻烦|帮我|请|批量|一起|统一| +)+/,'')
    .replace(/\(((?:来源|去向|供应商|领用人|备注|用途)[^()]+)\)/g,',$1,')
  let party='',note=''
  const intent=s.replace(/(?:说明|备注|用途|来源|去向|领用人|供应商|供应方)\s*[:=]?\s*[^,;、\n]*/g,tag=>tag.match(amount)?tag:' ')
  const kinds=actionPatterns.filter(([,pattern])=>pattern.test(intent)).map(([k])=>k)
  const incoming=/入库|采购|购入|到货|进货|归还|退回|退还|返库|买入|送来|发来/.test(intent)
  const outgoing=/出库|领用|领取|领了|领走|发给|发放|赠送|送给|报损|售出|卖出|损坏|(?:部|组|中心|公司)领/.test(intent)
  if(/核销|活动预留|释放预留|冲正|盘点/.test(intent))throw Error('请到相应的核销、预留、盘点或冲正入口办理')
  if(mode==='NEW'&&outgoing)throw Error('文字中包含出库操作，请从批量出库入口登记')
  if(mode!=='NEW'){
    s=s.replace(/(?:采购自|购自|来自)/g,'来源:')
    s=s.replace(/^([^,;、\n\d]{1,22}?(?:部|中心|公司|小组|团队|组))需要/,(_,v)=>v+'领用')
    s=markParties(cleanList(s))
    // A single labelled party or note outside the list belongs to this batch.
    const partyTag=/(?:来源|去向|供应商|供应方|领用人)\s*[:=]?\s*([^,;、\n]+)/g
    const noteTag=/(?:备注|用途|说明)\s*[:=]?\s*([^,;、\n]+)/g
    for(const [pattern,key] of [[noteTag,'note'],[partyTag,'party'],[noteTag,'note']]){
      const matches=[...s.matchAll(pattern)]
      if(matches.length===1&&(matches[0].index===0||s.endsWith(matches[0][0]))){
        const value=matches[0][1].trim()
        if(!value.match(amount)){
          if(key==='party')party=value
          else note=value
          s=cleanList(s.replace(matches[0][0],' '))
        }
      }
    }
    if((mode==='IN'&&outgoing)||(mode==='OUT'&&incoming)||kinds.length>1)
      throw Error('文字中的操作与本批类型不一致，请将不同类型分开登记')
    s=s.replace(/^(?:请|麻烦)?(?:给|发给|送给|赠送给?|从)?([^,;。:、\n]{1,38}?)(?:领用了?|领取了?|领走了?|领了|归还了?|退回了?|采购了?|发来|送来|到货)/,
      (m,v)=>{if(party||/^(?:今天|刚刚|本次|刚|新|又|已|收到|帮我|请|出库|入库)$/.test(v.trim())||/\d/.test(v))return m
        party=v.trim();return ''})
    s=s.replace(/^(?:发给|交给|送给|赠送给|给|从)\s*([^,;。:、\n\s\d]{1,28}?(?:部门|中心|公司|小组|团队|办公室|组|部))/,(_,v)=>{party=v;return ' '})
    s=s.replace(/(?:发给|交给|送给|赠送给|给|从)\s*([^,;。:、\n\s\d]{1,36}?(?:部|中心|公司|小组|团队|办公室|组)|[^,;。:、\n\s\d]{1,16})(?=\s|[,;。:、\n]|$|采购|领用|入库|出库)/,
      (_,v)=>{party=v.trim();return ' '})
    s=s.replace(/(?:统一|全部|都)?(?:用于|用作|做活动|做宣传|供活动)([^,;。\n]*)$/,(v)=>{note=v.trim();return ''})
  }
  s=s.replace(/^(?:请帮我|麻烦|帮我|今天|刚刚|刚才|刚|本次|请|需要|仓库|库存新增|新入库|待入库|一共|准备|已经|新到|新建|新增物品|新增|新买了|买了|新购入|登记|收到|新进|一批(?:物品|货品|货|商品)?|[:\s,])+/,'')
  s=s.replace(/(?:备注|说明|用途)\s*[:=]?[^,;、\n]*|(?:采购入库|退回入库|其他入库|对外赠送|销售出库|其他出库|报损出库|内部领用|出库|入库|领用|领取|领走|领了|发放|购入|采购|买入|到货|进货|退回|退还|返库|归还|赠送|报损|卖出|售出)(?:了)?/g,
    value=>/^(备注|说明|用途)/.test(value)?value:' ')
  return {s:cleanList(s),party,note,kind:kinds[0]}
}
const canon=v=>String(v||'').normalize('NFKC').toLowerCase().replace(/[，、,·_\s()（）:：-]/g,'').replaceAll('抱抱枕','抱枕').replaceAll('毫升','ml').replaceAll('厘米','cm').replaceAll('千克','kg').replaceAll('克','g').replace(/[×*]/g,'x')
export function completeName(r){
  const name=r.name.trim(),spec=r.spec?.trim()||''
  return spec&&!canon(name).endsWith(canon(spec))?name+'（'+spec+'）':name
}
function splitSpec(name){
  const tokens=[]
  const rest=name.replace(/\(([^()]+)\)/g,(_,spec)=>{tokens.push(spec);return ' '})
    .replace(specs,m=>{tokens.push(m);return ' '})
  const cleaned=cleanup(rest).replace(/(?<=[\u3400-\u9fff])\s+(?=[\u3400-\u9fff])/g,'').replace(/^[-·]+|[-·]+$/g,'').trim()
  return {name:cleaned,spec:tokens.join(' ')}
}
function stockIndex(items){
  const codes=new Map(),names=new Map(),active=[]
  for(const item of items){
    if(item.active===false)continue
    const name=canon(item.name)
    const entry={id:item.id,name,words:(item.name.match(specs)||[]).map(w=>normalizeWord(canon(w)))}
    active.push(entry)
    if(item.sku)codes.set(item.sku.toUpperCase(),entry)
    if(!names.has(name))names.set(name,[])
    names.get(name).push(entry)
  }
  return {active,codes,names}
}
const normalizeWord=v=>v.replace(/^([2-9]?x{0,4}[sml])码$/,'$1').replace('京东e卡','京东卡')
function candidates(name,spec,stock){
  if(!canon(name))return []
  const byCode=stock.codes.get(name.trim().toUpperCase())
  if(byCode&&!spec)return [byCode]
  const literal=stock.names.get(canon(name+spec))
  if(literal)return literal
  const words=[...name.split(/\s+/),...spec.split(/[\s,、\-]+/)].map(canon).filter(Boolean)
  const parts=words.flatMap(v=>v.match(/\d+元|京东e?卡/gi)?.join('')===v?v.match(/\d+元|京东e?卡/gi):[v])
  return stock.active.filter(i=>{
    const hit=normalizeWord(i.name)
    return parts.length>0&&parts.every(word=>{
      const v=normalizeWord(word)
      if(/^(?:\d?x{0,4}[sml])$/.test(v))
        return i.words.includes(v)
      if(/^\d/.test(v)&&/^[0-9]+(?:\.\d+)?(?:ml|kg|cm|g|元|l)$/.test(v))
        return hit.split(v).some((part,j,arr)=>j<arr.length-1&&!/[\d.]$/.test(part))
      return hit.includes(v)
    })
  })
}

// A number at a word boundary is a shorthand quantity. Keep shelf codes,
// measurements, SKUs and unlabelled year/model numbers intact.
function shortQuantity(s){
  const explicit=s.match(/(?:[xX×*]\s*|(?:^|[\s,]))(\d+)\s*$/)||s.match(/^(\d+)\s+/)
  if(explicit)return explicit
  return s.match(/(?<=[\u3400-\u9fff)])(\d{1,3})(?=,|$)/)||s.match(/[,\s](\d+)(?=,)/)
}

const vagueAmount=new RegExp('(?:约|至少|至多|差不多|近|大概|上下|负)\\s*'+number+'|'+number+'\\s*(?:'+unitPattern+')?(?:左右|上下|多|余)|'+number+'\\s*[-~至到]\\s*'+number+'(?=\\s*(?:'+unitPattern+')|\\s*$)')

function draftFrom(raw,meta,mode,stock){
  let {s,data}=parts(raw)
  data={...meta,...data}
  const quantities=[...s.matchAll(amount)]
  let q,unit=''
  const warnings=[]
  if(quantities.length===1){
    const match=quantities[0]
    q=parseWhole(match[1]);unit=match[2]
    s=s.slice(0,match.index).replace(/(?:[×*]|(?<=[\s\u3400-\u9fff)])[xX])\s*$/,' ')+' '+s.slice(match.index+match[0].length)
  }else if(!quantities.length){
    const shorthand=shortQuantity(s)
    if(shorthand){
      q=parseWhole(shorthand[1]);s=s.slice(0,shorthand.index)+' '+s.slice(shorthand.index+shorthand[0].length)
    }
  }
  if(quantities.length>1||packaging.test(raw)){
    if(packaging.test(raw)){
      unit=quantities.at(-1)?.[2]||''
      s=s.replace(amount,' ').replace(/(?:每箱|每盒|每包|每袋|每套|每个|各装)\s*(?:含|装|有)?|[×*]/g,' ')
    }
    q=undefined;warnings.push('包含多种数量，请填写实际总数')
  }
  if(vagueAmount.test(raw.replace(/[a-z]-?\d+(?:[-‐–]\d+)*/gi,''))){
    s=s.replace(/[零一二两三四五六七八九十百千万\d]+\s*(?:[-~至到]\s*)?$/,' ')
    q=undefined;warnings.push('数量不确定，请填写准确数量')
  }
  s=cleanup(s.replace(/(?:总共|一共|共有|总计|共计|合计|各有|一批|数量为|各|共|都|总数|另有|另加|再加|还有|加上)/g,' ').replace(/^[和及与+,、\s]+|[和及与+,、\s]+$/g,''))
  if(data.name)s=data.name
  s=cleanup(s.replace(/(?:大约|至少|至多|差不多|约|左右|上下|大概|近)$/,''))
  const base=splitSpec(s)
  const spec=[base.spec,data.spec].filter(Boolean).join(' ')
  const name=base.name||(!spec?s:meta.previousName||'')
  if(data.unit&&unit&&data.unit!==unit){warnings.push('描述有冲突，请填写实际总数');q=undefined}
  if(q===undefined&&!warnings.length)warnings.push('请核对数量')
  const row={raw,name,spec,quantity:q,unit:data.unit||unit||'',note:data.note||'',party:data.party||'',
    sku:data.sku||'',category:data.category||'',threshold:data.threshold??0,location:data.location||'',
    for_prize:data.for_prize??false,warnings}
  if(mode==='NEW')return row
  // Never ignore a contradictory code and name description.
  const byName=candidates(name,spec,stock)
  const coded=stock.codes.get(data.sku?.toUpperCase())
  const matches=!data.sku?byName:coded&&((!name&&!spec)||byName.includes(coded))?[coded]:[]
  // A carton may contain multiple pieces. Require the operator to supply the actual count.
  if(q!=null&&/^(箱|打)$/.test(unit)){
    row.quantity=undefined
    warnings.push('请核对包装内的实际总数')
  }
  row.candidates=matches.map(i=>i.id)
  row.itemId=matches.length===1?matches[0].id:undefined
  return row
}

const packaging=/(?:每箱|每盒|每包|每袋|每套|每个|一箱装|各装|[零〇一二两三四五六七八九十百千万\d]\s*[箱包袋套盒组]\s*[×*xX]\s*\d)/
function splitAmounts(str){
  const masked=str.replace(limit,v=>' '.repeat(v.length)).replace(/(?:备注|说明|用途)\s*[:=]?\s*[^,]*/g,v=>' '.repeat(v.length))
  const counts=[...masked.matchAll(amount)]
  if(counts.length<2||packaging.test(str))return [str]
  const startsWithNumber=!cleanup(str.slice(0,counts[0].index))
  const cuts=[]
  for(let j=0;j<counts.length-1;j++){
    const first=counts[j],next=counts[j+1],pos=first.index+first[0].length
    const between=str.slice(pos,next.index)
    const joint=/(?:和|以及|还有|另加|加上|再加|\+|、|及|与)/.exec(between)
    if(joint)cuts.push(pos+joint.index)
    else if(cleanup(between))cuts.push(startsWithNumber?next.index:pos)
    else return [str]
  }
  return [0,...cuts].map((start,i)=>cleanup(str.slice(start,cuts[i])).replace(/^(?:和|以及|还有|另加|加上|再加|及|与)\s*/,'' )).filter(Boolean)
}

function splitClauses(str){
  const pending=[]
  let current=[],hasQuantity=false,hasSku=false
  const flush=()=>{
    if(current.length)pending.push(current.join(','))
    current=[]
    hasQuantity=hasSku=false
  }
  for(const part of str.split(/[,、]/).map(cleanup).filter(Boolean)){
    const {s,data}=parts(part)
    const stripped=cleanup(s.replace(specs,' '))
    const found=!!stripped.match(amount)||!!shortQuantity(stripped)
    const hasName=data.name||cleanup(stripped.replace(amount,' ').replace(/^(?:都|统一|共|各|还有|\d+)$/,''))
    const metadata=/^(?:库位|放在|备注|分类|单位|规格|型号|颜色|尺码|预警|货号|编码|每)/.test(part)
    if(current.length&&hasQuantity&&(data.name||(data.sku&&(hasSku||found))||((hasName||found)&&!metadata)))flush()
    current.push(part)
    hasQuantity||=found
    hasSku||=!!data.sku
  }
  flush()
  return pending
}

export function recognizeInventory(text,{mode='NEW',items=[]}={}){
  if(!text.trim())throw Error('请输入物品描述')
  if(text.length>12000)throw Error('单次最多识别 12000 字，请分批粘贴')
  const input=text.normalize('NFKC').replace(/[ \t\u3000]+/g,' ').replace(/\r\n?/g,'\n')
    .replace(/([A-Za-z0-9]) +(?=区|仓|库|号柜|号架|架|柜|层|排)/g,'$1')
    .replace(/(?<=\d),(?=\d{3}(?!\d))/g,'').replace(/[。；;]/g,';')
    .replace(/(?<=[\u4e00-\u9fff)]) *([xX×*]) *(\d+)(?=\s+[^\d\s]|[,;\n]|$)/g,' ×$2')
    .replace(/(×\d+) +(?=[^\d\s,;]+? *×\d+)/g,'$1,')
    .replace(/(^|[;\n])\s*(?:[•●]|-(?=\s+[^\d])|[0-9]{1,3}(?:[、]|\.\s+))/g,'$1').trim()
  const batch=context(input,mode)
  const stock=mode==='NEW'?null:stockIndex(items)
  const rows=[]
  for(let sentence of batch.s.split(/[;\n]/).map(cleanup).filter(Boolean)){
    const shared={}
    sentence=sentence.replace(/(?:都|均|全部|统一)(?:是奖品|可作奖品|作为奖品|不作奖品|不是奖品|仅自用)/,
      v=>{shared.for_prize=!/不|仅/.test(v);return ''})
    sentence=sentence.replace(/(?:预警(?:值)?(?:都|均|统一)(?:为|是|设为)?|(?:都|均|统一)(?:设置)?预警值?(?:为|是|设为)?)\s*([零〇一二两三四五六七八九十百千万\d]+)([个件只枚张套本袋包箱盒瓶支条把双对份])?/,
      (v,n)=>{const val=parseWhole(n);if(val==null)return v;shared.threshold=val;return ''})
    sentence=sentence.replace(/(?:统一|全部|都|均|一起)(?:存放|存入|放入|放|存)(?:到|在|于)?\s*([^,;]+)/,
      (_,v)=>{shared.location=v.trim();return ''})
    const each=sentence.match(new RegExp('^(.+?)各(?:有)?\\s*('+number+')\\s*('+unitPattern+')(.*)$'))
    if(each){
      const names=splitNames(each[1].replaceAll(',','、'))
      const extra=parts(each[4])
      if(names.length>1&&!extra.s){
        for(const n of names)rows.push(draftFrom(n+' '+each[2]+each[3],{...shared,...extra.data},mode,stock))
        continue
      }
    }
    let previousName=''
    for(const clause of splitClauses(sentence)){
      const pieces=splitAmounts(clause)
      for(const raw of pieces){
        const row=draftFrom(raw,{...shared,previousName},mode,stock)
        previousName=row.name
        if(row.raw && !row.name&&!row.spec&&row.quantity===undefined&&Object.keys(parts(raw).data).length===0)continue
        rows.push(row)
      }
    }
  }
  if(!rows.length)throw Error('没有找到物品，请补充物品名称')
  if(rows.length>1000)throw Error('每批最多 1000 种物品，请分批处理')
  return {rows,party:batch.party,note:batch.note,kind:batch.kind}
}
