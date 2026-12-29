import {galleryFor} from '../web/src/gallery.js'
import test from 'node:test'
import assert from 'node:assert/strict'
import {groupProducts,partsOf,pickOptions,matching,productName} from '../web/src/products.js'
import {cardsFor,previewCatalog,mayApply} from '../web/src/shop.js'
import {stockRows} from '../web/src/api/excel.js'
import {filterItems} from '../web/src/domain.js'
import {newLine,checkBatch} from '../web/src/inventoryBatch.js'
function product(id,suffix,n=3){
  return {id,name:'圆领短袖'+suffix,unit:'件',category:'文化衫',active:true,on_hand:n+1,reserved:1,available:n,
    shop_listed:true,shop_enabled:true,shop_category:'服饰',image_key:'pic'+id,shop_order:id}
}
const items=[product(1,'（男款-蓝色）（M）'),product(2,'（女款-蓝色）（S）',0),product(3,'（女款-蓝色）（L）'),product(4,'（女款-红色）（XL）')]
test('同款跨图片、颜色、款式归一；主条目加总，私有库存不混入',()=>{
  const stock=[...items,{...product(5,'（M）'),private_owner_id:123}]
  const groups=groupProducts(stock)
  assert.equal(groups.length,2)
  assert.deepEqual([groups[0].on_hand,groups[0].reserved,groups[0].available],[13,4,9])
  assert.equal(cardsFor(stock)[0].variants.length,4)
  assert.equal(previewCatalog(stock).length,4)
  assert.deepEqual(filterItems(stock,{text:'女蓝L'}).map(i=>i.id),[3])
})
test('联动选项只定位实际存在的组合，改颜色后不沿用旧尺码',()=>{
  const [g]=cardsFor(previewCatalog(items))
  let p=pickOptions(g,{},'spec','女款')
  p=pickOptions(g,p,'color','蓝色')
  assert.equal(matching(g.variants,p).length,2)
  assert.equal(mayApply(matching(g.variants,{...p,size:'S'})[0]),false)
  p=pickOptions(g,p,'size','L')
  assert.equal(matching(g.variants,p)[0].id,3)
  p=pickOptions(g,p,'color','红色')
  assert.equal(p.size,'XL')
  assert.equal(matching(g.variants,p)[0].image_key,'pic4')
  assert.equal(cardsFor(previewCatalog(items),{keyword:'女红L'}).length,0)
})
test('一般规格、单色、单尺码和同款多图均能解析',()=>{
  const pairs=['杯（红色）','杯（粉色）','衣（XL）','衣（M）','水（500ml）','水（1L）'].map((name,id)=>({id,name}))
  assert.deepEqual(groupProducts(pairs).map(g=>g.variants.length),[2,2,2])
  assert.equal(partsOf({name:'卫衣（XXL）'}).size,'2XL')
  assert.equal(partsOf({name:'清洁系列摆件-款式A（5cm*8cm）'}).title,'清洁系列摆件')
  for(const row of [{spec:'大号',color:'冰川蓝',size:'160'},{spec:'男款',color:'红色',size:'S'}])
    assert.deepEqual(partsOf({name:productName({name:'商品',...row})}),{title:'商品',...row})
})
test('手工与导入建档名称一致，兼容旧模板，拒绝重复组合',()=>{
  const line=newLine('NEW',{name:'背包',spec:'大号',color:'蓝色',size:'M'})
  const result=checkBatch({mode:'NEW',items:[],rows:[line,{...line}]})
  assert.equal(result.invalid.length,1)
  const [a,b]=stockRows([{物品名称:'背包',规格:'大号',颜色:'蓝色',尺码:'M'},{物品名称:'背包（小号）'}])
  assert.equal(a.name,result.payload.rows[0].name)
  assert.equal(b.name,'背包（小号）')
})
test('旧组合名和新分栏建档不能创建重复规格',()=>{
  const row=newLine('NEW',{name:'圆领短袖',spec:'女款',color:'蓝色',size:'L'})
  assert.equal(checkBatch({mode:'NEW',items,rows:[row]}).invalid.length,1)
  assert.equal(checkBatch({mode:'NEW',items,rows:[{...row,size:'M'}]}).invalid.length,0)
})

test('按款式和颜色限定配图范围，同款各尺码共享相册且不会借用其他款式的图',()=>{
  const [group]=cardsFor(previewCatalog([...items,product(5,'（男款-红色）（L）')]))
  const select=picks=>matching(group.variants,picks)
  assert.deepEqual(select({spec:'女款',color:null}).map(v=>v.id).sort(),[2,3,4])
  assert.deepEqual(select({spec:null,color:'蓝色'}).map(v=>v.id).sort(),[1,2,3])
  const blue=select({spec:'女款',color:'蓝色'})
  assert.deepEqual(blue.map(v=>v.id),[2,3])
  for(const row of blue)Object.assign(row,{image_key:'front',extra_images:['back']})
  assert.deepEqual(galleryFor(blue),['front','back'])
  assert.deepEqual(galleryFor(select({spec:'男款',color:'蓝色'})),['pic1'])
  assert.deepEqual(galleryFor(select({spec:'女款',color:'红色'})),['pic4'])
  blue[0].image_key=null
  assert.deepEqual(galleryFor(select({spec:'女款',color:'蓝色',size:'S'})),[])
})
