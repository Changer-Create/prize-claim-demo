import test from 'node:test'
import assert from 'node:assert/strict'
import { bannerLines, claimGuide, posterFileName } from '../web/src/claimGuide.js'

const text=activity=>JSON.stringify(claimGuide(activity))
const staff={claim_mode:'STAFF_VERIFY',allow_department_proxy:true}

test('the staff poster uses employee button labels and only includes enabled pickup methods',()=>{
  const copy=text({...staff,description:'仅供内部',winner_count:123456})
  for(const button of ['查询我的奖品','生成统一领取二维码','出示领取码','一键代领','核对清单']) assert.ok(copy.includes(button))
  assert.doesNotMatch(copy,/确认签收全部|仅供内部|123456/)
  assert.doesNotMatch(text({...staff,allow_department_proxy:false}),/一键代领/)
  assert.doesNotMatch(text({claim_mode:'STAFF_VERIFY'}),/一键代领/)
})

test('self claim requires receipt before confirming, even if a proxy flag remains set',()=>{
  const copy=text({...staff,claim_mode:'SELF_CLAIM'})
  assert.match(copy,/收到全部奖品后.*确认签收全部/)
  assert.doesNotMatch(copy,/一键代领|领取码|核销/)
})

test('the global poster selects both activity and department',()=>{
  assert.match(text(),/选择活动和部门/)
  assert.doesNotMatch(text(staff),/选择活动和部门/)
})

test('short, multiline and long event titles fit in the ribbon and filename',()=>{
  assert.deepEqual(bannerLines('  现场\n领奖  '),['现场 领奖'])
  assert.deepEqual(bannerLines(''),['现场领奖'])
  assert.equal(bannerLines('夏'.repeat(12)).join(''),'夏'.repeat(12))
  for(const n of [1,11,12,35,36,37,200]){
    const lines=bannerLines('抽'.repeat(n))
    assert.ok(lines.length<=2 && lines.every(s=>s.length<=18))
    assert.equal(lines.join('').endsWith('…'),n>36)
  }
  assert.equal(posterFileName('活动/ A:*?'),'活动_ A___-扫码领奖指引.png')
})
