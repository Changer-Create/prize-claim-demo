import qrcode from 'qrcode-generator'

// Internal links must never be sent to a third-party QR service.
export function shopQR(link){
  const qr=qrcode(0,'M')
  qr.addData(link)
  qr.make()
  const count=qr.getModuleCount(), padding=4, scale=14
  const canvas=document.createElement('canvas')
  canvas.width=canvas.height=(count+padding*2)*scale
  const ctx=canvas.getContext('2d')
  ctx.fillStyle='white'
  ctx.fillRect(0,0,canvas.width,canvas.height)
  ctx.fillStyle='#071c40'
  for(let y=0;y<count;y++)for(let x=0;x<count;x++){
    if(qr.isDark(y,x))ctx.fillRect((x+padding)*scale,(y+padding)*scale,scale,scale)
  }
  return canvas.toDataURL('image/png')
}
