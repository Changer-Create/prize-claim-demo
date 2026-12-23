import test from 'node:test'
import assert from 'node:assert/strict'
import { pendingGroups,planAllocations } from '../web/src/allocation.js'

const rows=[1,3,1].map((quantity,id)=>({id,quantity,status:'PENDING',prize_name:'试用装'}))
test('pending counts include multi-unit wins and exclude regular records',()=>{
  const grouped=pendingGroups([...rows,{...rows[0],prize_name:'贴纸'},{...rows[0],status:'WAITING'}])
  assert.deepEqual(grouped.map(g=>[g.name,g.rows.length,g.quantity]),[['试用装',3,5],['贴纸',1,1]])
})
test('allocation preview preserves each winner and each stock quantity in order',()=>{
  const split=[{itemId:6,quantity:2},{itemId:3,quantity:3}]
  assert.deepEqual(planAllocations(rows,split).map(x=>[x.row.id,x.itemId,x.quantity]),[[0,6,1],[1,6,1],[1,3,2],[2,3,1]])
  for(const quantity of [0,1,4,6,1.5,NaN,undefined]) assert.deepEqual(planAllocations(rows,[{itemId:2,quantity}]),[])
  for(let count=1;count<=40;count++){
    const people=Array.from({length:count},(_,id)=>({id,quantity:1+id%3}))
    const total=people.reduce((s,x)=>s+x.quantity,0)
    for(let q=1;q<total;q++){
      const lines=planAllocations(people,[{itemId:91,quantity:q},{itemId:33,quantity:total-q}])
      const qty=matches=>lines.filter(matches).reduce((sum,x)=>sum+x.quantity,0)
      for(const person of people) assert.equal(qty(l=>l.row.id===person.id),person.quantity)
      assert.equal(qty(l=>l.itemId===91),q)
      assert.equal(qty(l=>l.itemId===33),total-q)
    }
  }
})
