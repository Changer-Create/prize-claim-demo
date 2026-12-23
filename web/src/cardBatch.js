export const phases = {
  DRAFT:'待发布', SCHEDULED:'待开放', OPEN:'领取中', PAUSED:'已暂停', ENDED:'已截止'
}
export const actions = {
  QUERY:'查询卡片', DISCOVER:'查找批次', REVEAL:'发出卡密', VIEWED:'显示回执', CONFIRM:'确认领取'
}
export const outcomes = {
  SUCCESS:'成功', NO_MATCH:'姓名工号不匹配', INCOMPLETE:'信息不完整', UNAVAILABLE:'入口不可用',
  RATE_LIMITED:'查询限频', ERROR:'操作异常'
}
export function stageCounts(batch) {
  return [
    {name:'未查询', value:batch.total-batch.queried, color:'#b7c7e1'},
    {name:'已查询', value:batch.queried-batch.viewed, color:'#3073ff'},
    {name:'已查看卡密', value:batch.viewed-batch.confirmed, color:'#8968ec'},
    {name:'已确认领取', value:batch.confirmed, color:'#079b81'}
  ]
}

// Native datetime-local displays wall time without translating it to the browser's timezone.
export function shanghaiInput(iso) {
  if(iso==null || iso==='') return ''
  const instant=typeof iso==='number'?iso:Date.parse(iso)
  if(!Number.isFinite(instant)) throw new Error('请填写有效的北京时间')
  return new Date(instant+8*3600*1000).toISOString().slice(0,16)
}
export function shanghaiIso(input) {
  if(!input) return null
  const ms=Date.parse(input+':00+08:00')
  if(!Number.isFinite(ms) || shanghaiInput(ms)!==input) throw new Error('请填写有效的北京时间')
  return new Date(ms).toISOString()
}
export function schedulePayload(draft,action,now=Date.now()) {
  const name=draft.name.trim()
  if(!name) throw new Error('请输入批次名称')
  const opensAt=shanghaiIso(draft.opens), closesAt=shanghaiIso(draft.closes)
  if(opensAt && closesAt && opensAt>=closesAt) throw new Error('截止时间必须晚于开放时间')
  if(action==='publish' && closesAt && Date.parse(closesAt)<=now) throw new Error('截止时间已过，请调整后再发布')
  return {name,opensAt,closesAt,action,revision:draft.revision}
}
