const endpoint = import.meta.env?.VITE_LOCAL_API === '1' && import.meta.env.DEV
  ? '/api'
  : 'https://bjjralybdcuczwllxbvo.supabase.co/functions/v1/prize-system'
const tokenKey = 'creative_inventory_session'
const userKey = 'creative_inventory_account'
const publicPath = /^\/(?:public\/|activities\/public\/|cards\/public\/|auth\/login$|health$)/

export function user() {
  try { return JSON.parse(sessionStorage.getItem(userKey) || 'null') || {} }
  catch { return {} }
}
export function signedIn() {
  return Boolean(sessionStorage.getItem(tokenKey)) && ['ADMIN','SUPER_ADMIN','STAFF'].includes(user().role)
}
export function saveSession(data) {
  sessionStorage.setItem(tokenKey, data.token)
  sessionStorage.setItem(userKey, JSON.stringify(data.user))
}
export function clearSession() {
  sessionStorage.removeItem(tokenKey)
  sessionStorage.removeItem(userKey)
}
export async function logout() {
  try { await api.post('/auth/logout', {}) } catch { /* clear this tab even offline */ }
  finally { clearSession(); location.hash = '/login' }
}

export class NetworkError extends Error {}

async function request(method, path, data, options = {}) {
  if (!/^\/[a-zA-Z0-9_/-]+$/.test(path)) throw new Error('请求地址无效')
  const params = new URLSearchParams({ ...options.params, client: 'github-system' })
  const headers = {}
  const session = sessionStorage.getItem(tokenKey)
  if (session && !publicPath.test(path)) headers.Authorization = 'Bearer ' + session
  const controller = new AbortController()
  const abort = () => controller.abort()
  if(options.signal?.aborted) abort()
  else options.signal?.addEventListener('abort',abort,{once:true})
  const cancel = setTimeout(() => controller.abort(), 45000)
  let body
  if (data instanceof FormData) body = data
  else if (data != null) { headers['Content-Type'] = 'application/json'; body = JSON.stringify(data) }
  try {
    const response = await fetch(endpoint + path + '?' + params, {
      method, headers, body, signal: controller.signal, cache: 'no-store', credentials: 'omit', redirect: 'error'
    })
    if (!response.ok) {
      const info = await response.json().catch(() => ({}))
      if (response.status === 401 && !publicPath.test(path) && session === sessionStorage.getItem(tokenKey)) {
        clearSession()
        if (!location.hash.startsWith('#/login')) location.hash = '/login?redirect=' + encodeURIComponent(location.hash.slice(1))
      }
      if(path.startsWith('/inventory/')&&typeof info?.message==='string'){
        info.message=info.message.replace('编码或名称重复','物品名称重复').replace('物品名称、编码或中奖记录重复','物品名称重复')
      }
      const error = new Error(info?.message || '请求未完成，请刷新后重试')
      error.response = { status: response.status, data: info }
      throw error
    }
    return { data: options.responseType === 'blob' ? await response.blob() : await response.json() }
  } catch (error) {
    if (error.response) throw error
    if (controller.signal.aborted || error instanceof TypeError || ['AbortError', 'TimeoutError', 'NetworkError'].includes(error.name)) {
      throw new NetworkError('网络连接中断，请刷新核对记录后再操作', { cause: error })
    }
    throw new Error('服务响应异常，请刷新后重试', { cause: error })
  } finally { clearTimeout(cancel); options.signal?.removeEventListener('abort',abort) }
}
export const api = {
  get: (p, options) => request('GET', p, null, options),
  post: (p, data, options) => request('POST',p,data,options),
  put: (p,data) => request('PUT',p,data),
  patch: (p,data) => request('PATCH',p,data),
  delete: p => request('DELETE',p)
}
export const errorMessage = e => e.response?.data?.message || e.message || '操作失败'
export function report(e) {
  if (e !== 'cancel' && e !== 'close') ElMessage.error(errorMessage(e))
}
export function download(blob,name) {
  const a = document.createElement('a')
  a.href = URL.createObjectURL(blob)
  a.download = name.replace(/[\\/:*?"<>|]/g, '_')
  a.click()
  setTimeout(() => URL.revokeObjectURL(a.href), 10000)
}
export async function downloadApi(path,name) {
  try { download((await api.get(path,{ responseType:'blob' })).data,name) } catch(e) { report(e) }
}
