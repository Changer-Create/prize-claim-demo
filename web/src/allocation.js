export function pendingGroups(rows) {
  const result=new Map()
  for(const row of rows) {
    if(row.status!=='PENDING') continue
    if(!result.has(row.prize_name)) result.set(row.prize_name,{name:row.prize_name,rows:[],quantity:0})
    const group=result.get(row.prize_name)
    group.rows.push(row)
    group.quantity+=row.quantity
  }
  return [...result.values()]
}

// Match the database's first-to-last unit ranges. No rounding or preference is implied.
export function planAllocations(rows,picks){
  const result=[]
  let index=0,used=0
  for (const row of rows){
    let left=row.quantity
    while(left>0){
      const pick=picks[index]
      if(!Number.isSafeInteger(pick?.quantity) || pick.quantity<=used) return []
      const quantity=Math.min(left,pick.quantity-used)
      result.push({row,itemId:pick.itemId,quantity,key:row.id+'-'+index})
      used+=quantity
      left-=quantity
      if(used===pick.quantity){ index++; used=0 }
    }
  }
  return index===picks.length && used===0 ? result : []
}
