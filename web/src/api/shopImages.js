import { reactive,ref,onBeforeUnmount } from 'vue'
import { photoKeys } from '../gallery.js'
import { api } from './client.js'

// A view-local cache, never persisted or shared between private links.
export function useShopImages(token=null,onDenied=()=>{}) {
  const images=reactive({}), failed=ref(false)
  let version=0
  function clear(){
    version++
    Object.keys(images).forEach(key=>delete images[key])
    failed.value=false
  }
  onBeforeUnmount(clear)
  async function fetchImages(items) {
    const serial=++version
    const keys=[...new Set(items.map(i=>i.image_key).concat(items.flatMap(photoKeys)).filter(key=>key&&!images[key]))]
    failed.value=false
    const path=token===null?'/inventory/shop/images':'/public/shop/images'
    async function worker(){
      while(serial===version && keys.length) {
        const next=keys.splice(0,8)
        try {
          const {data}=await api.post(path,{keys:next,...(token===null?{}:{token})})
          if(serial!==version)return
          for(const key of next){
            if(data[key]?.startsWith('data:image/webp;base64,'))images[key]=data[key]
            else failed.value=true
          }
        } catch(e) {
          if(serial!==version)return
          if(e.response?.status===403){clear();onDenied(e);return}
          failed.value=true
          return
        }
      }
    }
    await Promise.all([worker(),worker()])
  }
  return {images,failed,fetchImages,clear}
}

export async function compressPicture(file){
  if(!file || !['image/png','image/jpeg','image/webp'].includes(file.type) || file.size>16*1024*1024)
    throw new Error('请选择 16 MB 以内的 JPG、PNG 或 WebP 图片')
  const url=URL.createObjectURL(file)
  try {
    const photo=new Image()
    photo.src=url
    await photo.decode().catch(()=>{throw new Error('图片读取失败，请换一张')})
    const canvas=document.createElement('canvas')
    for(const edge of [640,480,360]){
      const ratio=Math.min(1,edge/Math.max(photo.naturalWidth,photo.naturalHeight))
      canvas.width=Math.max(1,Math.round(photo.naturalWidth*ratio))
      canvas.height=Math.max(1,Math.round(photo.naturalHeight*ratio))
      const ctx=canvas.getContext('2d')
      ctx.imageSmoothingQuality='high'
      ctx.drawImage(photo,0,0,canvas.width,canvas.height)
      const result=canvas.toDataURL('image/webp',0.82)
      if(!result.startsWith('data:image/webp;base64,'))throw new Error('当前浏览器无法压缩为 WebP，请使用 Chrome 或 Edge 上传')
      if(result.length<=190000)return result
    }
    throw new Error('图片压缩后仍过大，请换一张')
  } finally {URL.revokeObjectURL(url)}
}
