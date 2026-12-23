import { NetworkError, report } from './client.js'

// 仅用于只读查询。签收或核销请求即使断网，也可能已经写入成功。
export function isQueryConnectionError(error) {
  return error instanceof NetworkError || [408, 504].includes(error?.response?.status)
}

export function reportPrizeQuery(error) {
  if (!isQueryConnectionError(error)) return report(error)
  return ElMessageBox.alert('请联系现场工作人员，用备用纸质版签收', '网络连接失败', {
    type: 'warning', confirmButtonText: '我知道了', showClose: false,
    customStyle: { maxWidth: 'min(420px, calc(100vw - 32px))' }
  }).catch(report)
}
