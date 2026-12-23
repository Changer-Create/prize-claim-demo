import {cardColumns} from './excel.js'
import {download} from './client.js'

export async function cardTemplateBlob() {
  const write=(await import('write-excel-file/browser')).default
  const header=cardColumns.map(value=>({
    value,height:26,alignVertical:'center',fontWeight:'bold',backgroundColor:'#E3EDF8',textColor:'#163768'
  }))
  // Blank text cells protect leading zeroes on entry without an example the operator could accidentally issue.
  const rows=Array.from({length:10000},()=>cardColumns.map(()=>({type:String,value:'',format:'@'})))
  return write([header,...rows],{worker:false,sheet:'京东卡分配名单',stickyRowsCount:1,
    columns:[22,24,36,40].map(width=>({width}))}).toBlob()
}

export async function downloadCardTemplate() {
  download(await cardTemplateBlob(),'京东卡导入模板.xlsx')
}
