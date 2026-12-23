// Only public activity information belongs in the shareable artwork.
export function claimGuide(activity) {
  const self=activity?.claim_mode==='SELF_CLAIM'
  const global=!activity
  const proxy=global || (!self && activity.allow_department_proxy===true)
  const query=['查询奖品','输入本人的姓名和工号，点击「查询我的奖品」。']
  const steps=self ? [query,
    ['领取实物','核对奖品名称和数量，向工作人员领取全部奖品。'],
    ['确认签收','收到全部奖品后，点击「确认签收全部」并再次确认。']
  ] : [query,
    ['生成领取码','核对奖品和数量，点击「生成统一领取二维码」并确认。'],
    ['出示领取码','向工作人员出示手机上的领取码，扫码核销后领取奖品。']
  ]
  const note=proxy ? ['同部门代领',
    '征得同事同意后，填写本人信息，点「一键代领」。',
    (global?'选择活动和部门，':'选择本部门，')+'勾选奖品，核对清单后生成领取码。'
  ] : self ? ['签收提醒','请先清点实物。数量或款式有误时，','请联系现场工作人员，核对无误后再签收。']
    : ['领奖提醒','海报上的二维码用于查询奖品。','请把手机上生成的领取码出示给工作人员。']
  return {steps,note}
}

// Long names wrap inside the banner. The download name and dialog retain the full title.
export function bannerLines(title) {
  const chars=Array.from(title.trim().replace(/\s+/g,' ') || '现场领奖')
  if(chars.length<=11) return [chars.join('')]
  const visible=chars.length>36 ? [...chars.slice(0,35),'…'] : chars
  const pivot=Math.ceil(visible.length/2)
  return [visible.slice(0,pivot).join(''),visible.slice(pivot).join('')]
}

export function posterFileName(title){
  return title.replace(/[<>:"/\\|?*\u0000-\u001f]/g,'_').slice(0,90)+'-扫码领奖指引.png'
}
