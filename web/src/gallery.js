// The cover stays compatible with clients which only display one photo.
export const photoKeys=item=>item?.image_key?[item.image_key,...(item.extra_images||[])]:[]
export const galleryFor=variants=>[...new Set(variants.flatMap(photoKeys))]
export const asList=value=>Array.isArray(value)?value:value?[value]:[]
