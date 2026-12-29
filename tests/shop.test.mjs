import test from 'node:test'
import assert from 'node:assert/strict'
import { cardsFor, categoriesFor, previewCatalog, matchesShop, newReceipt, receiptPattern, receipts, buttonLabel, mayApply, sizeOf } from '../web/src/shop.js'
import {galleryFor,photoKeys} from '../web/src/gallery.js'
import { kinds,canReverse } from '../web/src/domain.js'
const shirt=(size,available,enabled=true)=>({id:size,name:'品牌圆领短袖文化衫（女款-蓝色）（'+size+'）',enabled,available,unit:'件',category:'文化衫',image_key:'blue'})
const items=[shirt('2XL',3),shirt('L',0),shirt('M',2,false),shirt('XL',1),{id:5,name:'徽章',category:'联名周边',enabled:true,available:10,unit:'枚'}]

test('分类、搜索和可申领筛选组合，尺码精确匹配',()=>{
  assert.deepEqual(categoriesFor(items),['文化衫','联名周边'])
  assert.equal(cardsFor(items,{category:'联名周边',keyword:'蓝色'}).length,0)
  assert.equal(cardsFor(items,{keyword:'L',onlyAvailable:true}).length,0)
  for(const keyword of ['女款 蓝色 xl','蓝色 女 ＸＬ','蓝色女款XL','女蓝XL','女款蓝色XL码']){
    const result=cardsFor(items,{category:'文化衫',keyword,onlyAvailable:true})
    assert.equal(result[0].variants.length,1)
    assert.equal(result[0].variants[0].id,'XL',keyword)
  }
  assert.equal(cardsFor(items,{keyword:'XXL'})[0].variants[0].id,'2XL')
  assert.equal(matchesShop({name:'LIBY手提袋'},'L'),false)
  assert.equal(matchesShop({name:'帆布包',sku:'C-001'},'C-001'),false)
  assert.equal(matchesShop({name:'帆布包',sku:'C-001'},'帆布'),true)
})
test('同款不同照片合并，单位和分类隔离，库存和状态不混算',()=>{
  const cards=cardsFor(items)
  assert.equal(cards.length,2)
  assert.deepEqual(cards[0].variants.map(sizeOf),['M','L','XL','2XL'])
  assert.equal(cards[0].available,4)
  assert.equal(cardsFor(items,{onlyAvailable:true})[0].variants.length,2)
  assert.equal(cardsFor(items,{keyword:'M'})[0].available,2)
  assert.equal(buttonLabel(cardsFor(items,{keyword:'M'})[0]),'暂不开放')
  assert.equal(buttonLabel(cardsFor(items,{keyword:'L'})[0]),'已领完')
  assert.equal(mayApply(cards[0]),true)
  const changed=cardsFor([...items,{...shirt('3XL',3),image_key:'other'}])
  assert.equal(changed.length,2)
  assert.equal(changed[0].variants.at(-1).image_key,'other')
  for(const extra of [{category:'基础款'},{unit:'箱'}]){
    assert.equal(cardsFor([...items,{...shirt('3XL',3),...extra}]).length,3)
  }
})
test('本机只保留唯一、格式合法的随机申领凭证，限制 100 条',()=>{
  const id=newReceipt()
  assert.ok(receiptPattern.test(id))
  assert.deepEqual(receipts(JSON.stringify(['员工姓名',null,1,id,id])),[id])
  assert.deepEqual(receipts('{xx'),[])
  assert.equal(receipts(JSON.stringify(Array.from({length:103},newReceipt))).length,100)
})
test('申领流水由审批动作产生，不能以普通冲正重复增加库存',()=>{
  for(const kind of ['SHOP_HOLD','SHOP_RELEASE','SHOP_ISSUE']){
    assert.ok(kinds[kind])
    assert.equal(canReverse({kind,delta:-2}),false)
  }
})

test('后台预览只展示在用且已上架的库存，顺序、可用量和分类与员工目录一致',()=>{
  const row=Object.freeze({active:true,shop_listed:true,shop_enabled:true,category:'后台分类',
    shop_category:'文化衫',shop_order:8,name:'立小麒文化衫（L）',unit:'件',image_key:'blue',
    available:2,on_hand:12,reserved:10,sku:'内部编号',note:'内部备注'})
  const src=Object.freeze([
    {...row,id:10,shop_enabled:false,shop_order:1}, {...row,id:8,available:0,shop_order:0},
    {...row,id:5,shop_listed:false}, {...row,id:6,active:false}, {...row,id:4},
    {...row,id:2,name:'立小麒文化衫（M）'}, {...row,id:9,shop_order:2}
  ])
  const result=previewCatalog(src)
  assert.deepEqual(result.map(i=>i.id),[9,2,4,8,10])
  assert.deepEqual(result[0],{id:9,name:row.name,category:'文化衫',enabled:true,
    available:2,unit:'件',image_key:'blue'})
  assert.deepEqual(categoriesFor(result),['文化衫'])
  assert.deepEqual(cardsFor(result,{onlyAvailable:true})[0].variants.map(i=>i.id),[2,9,4])
  assert.equal(cardsFor(result)[0].available,6)
  assert.deepEqual(previewCatalog([]),[])
  assert.deepEqual(previewCatalog([{...row,active:true,shop_listed:true,private_owner_id:7}]),[])
})

test('橱窗相册保留顺序，同色跨尺码去重，排除未上架和私人图片',()=>{
  const item={...shirt('M',2),active:true,shop_listed:true,shop_enabled:true,extra_images:['back','detail']}
  const catalog=previewCatalog([item,{...item,id:2},{...item,shop_listed:false,image_key:'hidden'},
    {...item,private_owner_id:9,image_key:'private'}])
  assert.equal(catalog.length,2)
  assert.deepEqual(galleryFor(catalog),['blue','back','detail'])
  assert.deepEqual(photoKeys(shirt('L',1)),['blue'])
  assert.deepEqual(photoKeys(null),[])
})
