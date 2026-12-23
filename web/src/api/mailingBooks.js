import { download } from './client.js'
import { mailRows, mailingHeaders, shippingHeaders, shippingRow } from '../mailing.js'

export async function readMailRoster(file) {
  if(!file.name.toLowerCase().endsWith('.xlsx')||file.size>5242880)throw new Error('请选择 5 MB 以内的 .xlsx 文件')
  const { readSheet }=await import('read-excel-file/browser')
  return mailRows(await readSheet(file,{trim:true}))
}

export async function mailWorkbook(batch,entries){
  const template=!batch
  const write=(await import('write-excel-file/browser')).default
  const header=template?mailingHeaders:shippingHeaders
  const widths=template?[20,24,38]:[16,18,28,16,19,32,46,25,81]
  const title=header.map((value,i)=>({value,fontWeight:'bold',color:'#FFFFFF',backgroundColor:i===8?'#0953D3':'#17385E',height:26}))
  const rows=template?Array.from({length:1000},()=>[null,{value:'',type:String,format:'@'},null]):entries.map(row=>shippingRow(row).map((v,i)=>({
    value:String(v??''),type:String,alignVertical:'center',...(i===1||i===4?{format:'@'}:{}),...(i===8?{backgroundColor:'#EDF5FF',wrap:true}:i===6?{wrap:true}:{})
  })))
  const blob=await write([title,...rows],{
    worker:false,columns:widths.map(width=>({width})),
    sheet:template?'登记名单':'邮寄信息',stickyRowsCount:1
  }).toBlob()
  download(blob,template?'邮寄登记名单模板.xlsx':batch+'-邮寄信息.xlsx')
}
