import { handler } from './gateway.mjs'

const endpoint = Deno.env.get('SUPABASE_URL') + '/rest/v1/rpc/inventory_agent_rpc'
const service = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!
Deno.serve(handler(async (hash:string, op:string, data:unknown)=>{
  const result=await fetch(endpoint,{
    method:'POST',redirect:'error',
    headers:{'content-type':'application/json',apikey:service,Authorization:'Bearer '+service},
    body:JSON.stringify({p_hash:hash,p_op:op,p:data})
  })
  if(!result.ok)throw Error('RPC unavailable')
  return result.json()
}))
