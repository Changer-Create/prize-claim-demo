// Called only for the two authenticated card upload routes in the prize-system Edge Function.
const columns = ['姓名','工号','卡号','卡密']
const names = ['employeeName','employeeNo','cardNumber','cardPassword']
const maxRows = 10000

export function readCardWorkbook(excel,bytes) {
  // Keep Excel cell types: formatted output cannot restore omitted zeroes or rounded digits.
  const book=excel.read(bytes,{type:'array',sheetRows:maxRows+2,cellFormula:true})
  const fail = message => ({message})
  if (book.SheetNames.length!==1) return fail('每次仅可上传一张工作表，请按批次拆分文件')
  const sheet=book.Sheets[book.SheetNames[0]]
  if (!sheet?.['!ref']) return fail('请填写京东卡分配名单')
  const range=excel.utils.decode_range(sheet['!fullref'] || sheet['!ref'])
  if (range.e.r>maxRows || range.e.c>127) return fail('表格范围过大，请保留 1 至 10000 行数据和必要列')
  const keys=[]
  const cell=(r,c)=>sheet[excel.utils.encode_cell({r,c})]
  for(let c=0;c<=range.e.c;c++) keys.push(String(cell(0,c)?.v ?? '').trim())
  const indexes=columns.map(header=>keys.indexOf(header))
  if(indexes.includes(-1)) return fail('请按模板填写姓名、工号、卡号和卡密')
  if(columns.some((h,i)=>keys.lastIndexOf(h)!==indexes[i])) return fail('京东卡表头不能重复')
  const rows=[],errors=[]
  let invalid=0
  for(let r=1;r<=range.e.r;r++){
    const cells=indexes.map(c=>cell(r,c))
    if (cells.every(v=>!v?.f && !String(v?.v??'').trim())) continue
    const fields=columns.filter((_,i)=>{
      const v=cells[i]
      return v?.f || v?.t==='e' || (v?.v!=null && v.v!=='' && !['s','str'].includes(v.t))
    })
    if(fields.length){
      invalid++
      if(errors.length<100) errors.push({line:r+1,reason:fields.join('、')+'须为文本。请从原始资料重新粘贴，勿使用数字或公式'})
    }
    const obj={rowNumber:r+1}
    names.forEach((key,i)=>{obj[key]=String(cells[i]?.v??'').trim()})
    rows.push(obj)
  }
  if(invalid) return {message:'有 '+invalid+' 行格式异常，请修正后重试',errors,invalid,total:rows.length}
  if(!rows.length) return fail('请至少填写一行数据')
  return {rows}
}
