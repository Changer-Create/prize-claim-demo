set local lock_timeout='5s';

create table inventory.agents(
  id bigint generated always as identity primary key,
  owner_id bigint not null references award_cloud.users(id),
  name text not null check(length(name) between 1 and 40),
  key_hash text not null unique, suffix text not null,
  grants text[] not null, item_ids bigint[] not null default '{}',
  max_qty int not null check(max_qty between 1 and 100000),
  created_at timestamptz not null default now(), expires_at timestamptz not null,
  revoked_at timestamptz, revision int not null default 1
);
create table inventory.agent_log(
  id bigint generated always as identity primary key,
  agent_id bigint not null references inventory.agents(id),
  created_at timestamptz not null default clock_timestamp(),
  operation text not null, status integer not null, detail jsonb not null
);
create index agent_log_recent on inventory.agent_log(agent_id,id desc);
create table inventory.agent_receipts(
  agent_id bigint not null references inventory.agents(id), request_id uuid not null,
  fingerprint text not null, result jsonb not null, primary key(agent_id,request_id)
);
alter table inventory.agents enable row level security;
alter table inventory.agent_log enable row level security;
alter table inventory.agent_receipts enable row level security;
revoke all on inventory.agents,inventory.agent_log,inventory.agent_receipts from public,anon,authenticated,service_role;
grant select,insert on inventory.agents,inventory.agent_log,inventory.agent_receipts to service_role;
grant update on inventory.agents to service_role;
grant usage on sequence inventory.agents_id_seq,inventory.agent_log_id_seq to service_role;

create function inventory.manage_agents(uid bigint,p jsonb) returns jsonb
language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  op text:=p->>'action'; a inventory.agents; secret text; rights text[]; ids bigint[]; cap int;
  title text:=btrim(p->>'name'); days int; before_id bigint:=(p->>'before')::bigint;
begin
  if not exists(select from award_cloud.users where id=uid and role='SUPER_ADMIN') then raise exception '无管理权限'; end if;
  if op='list' then
    return jsonb_build_object('agents',coalesce((select jsonb_agg(to_jsonb(t) order by id desc) from (
      select id,name,suffix,grants,item_ids,max_qty,created_at,expires_at,revoked_at,revision
      from inventory.agents where owner_id=uid) t),'[]'));
  elsif op='logs' then
    return jsonb_build_object('logs',coalesce((select jsonb_agg(t order by id desc) from (
      select l.*,g.name from inventory.agent_log l join inventory.agents g on g.id=l.agent_id
      where g.owner_id=uid and (before_id is null or l.id<before_id)
        and (p->>'id' is null or g.id=(p->>'id')::bigint)
      order by l.id desc limit 50) t),'[]'));
  end if;
  if op is null or op not in ('create','edit','rotate','revoke') then raise exception '不支持此操作'; end if;
  if op<>'create' then
    select * into a from inventory.agents where id=(p->>'id')::bigint and owner_id=uid and revoked_at is null for update;
    if not found or a.revision is distinct from (p->>'revision')::int then raise exception '状态已变更，请刷新'; end if;
  end if;
  if op in ('create','rotate') then
    secret:='li_'||encode(extensions.gen_random_bytes(32),'hex');
    days:=inventory.whole(p->>'days',1,365);
  end if;
  if op in ('create','edit') then
    if coalesce(title,'')='' or length(title)>40 or title ~ '[[:cntrl:]]' then raise exception '请填写智能体名称'; end if;
    rights:=array(select distinct jsonb_array_elements_text(p->'grants'));
    if not ('stock'=any(rights)) or not (rights <@ array['stock','ledger','in','out']) then raise exception '权限无效'; end if;
    cap:=inventory.whole(p->>'maxQty',1,100000);
    ids:=array(select distinct value::bigint from jsonb_array_elements_text(p->'itemIds'));
    if p->>'scope'='shared' then ids:='{}';
    elsif p->>'scope' is distinct from 'selected' or cardinality(ids)=0 or cardinality(ids)<>(
      select count(*) from inventory.items where id=any(ids) and (private_owner_id is null or private_owner_id=uid)
    ) then raise exception '请明确选择允许访问的库存'; end if;
  end if;
  if op='create' then
    insert into inventory.agents(owner_id,name,key_hash,suffix,grants,item_ids,max_qty,expires_at)
      values(uid,title,encode(extensions.digest(secret,'sha256'),'hex'),right(secret,6),rights,ids,cap,now()+make_interval(days=>days))
      returning * into a;
  elsif op='edit' then
    update inventory.agents set name=title,grants=rights,item_ids=ids,max_qty=cap,revision=revision+1 where id=a.id returning * into a;
  elsif op='rotate' then
    update inventory.agents set key_hash=encode(extensions.digest(secret,'sha256'),'hex'),suffix=right(secret,6),
      expires_at=now()+make_interval(days=>days),revision=revision+1 where id=a.id returning * into a;
  else
    update inventory.agents set revoked_at=now(),revision=revision+1 where id=a.id returning * into a;
  end if;
  insert into inventory.agent_log(agent_id,operation,status,detail)
    values(a.id,op,200,jsonb_build_object('admin',uid,'name',a.name,'grants',a.grants,'itemIds',a.item_ids,'maxQty',a.max_qty,'expiresAt',a.expires_at));
  return jsonb_strip_nulls(jsonb_build_object('id',a.id,'key',secret));
end $$;
revoke all on function inventory.manage_agents(bigint,jsonb) from public,anon,authenticated;
grant execute on function inventory.manage_agents(bigint,jsonb) to service_role;

-- Reuse the existing validated, versioned manager session for control-plane actions.
do $$
declare src text:=pg_get_functiondef('award_cloud.dispatch_before_reconciliation(text,text,jsonb,text,text)'::regprocedure);
  anchor text:=$a$elsif p_method='GET' and p_path='/inventory/overview' then$a$;
begin
  if strpos(src,anchor)=0 then raise exception 'Missing inventory dispatcher'; end if;
  execute replace(src,anchor,$b$elsif p_method='POST' and p_path='/inventory/agents' then
      if u.role is distinct from 'SUPER_ADMIN' then
        return jsonb_build_object('status',403,'body',jsonb_build_object('message','仅超级管理员可管理智能体'));
      end if;
      answer:=inventory.manage_agents(u.id,p_body);
    $b$||anchor);
end $$;

-- Only the Edge Function may invoke this RPC. It passes a digest, never the bearer secret.
create function public.inventory_agent_rpc(p_hash text,p_op text,p jsonb) returns jsonb
language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  a inventory.agents; code int:=200; body jsonb; info jsonb:='{}'; query_text text;
  item bigint; cursor_id bigint; take_n int; v inventory.items; q int; rid uuid;
  previous inventory.agent_receipts; fingerprint_value text; movement jsonb; rev int;
begin
  select g.* into a from inventory.agents g join award_cloud.users u on u.id=g.owner_id
    where g.key_hash=p_hash and g.revoked_at is null and g.expires_at>clock_timestamp() and u.role='SUPER_ADMIN'
    for update of g;
  if not found or a.expires_at<=clock_timestamp() then
    return jsonb_build_object('status',401,'body',jsonb_build_object('message','密钥无效、已过期或已停用')); end if;
  if not award_cloud.allowed('agent:'||a.id,120) then
    return jsonb_build_object('status',429,'body',jsonb_build_object('message','请求过于频繁')); end if;
  if p_op='capabilities' then
    return jsonb_build_object('status',200,'body',jsonb_build_object('permissions',a.grants,'maxQty',a.max_qty)); end if;
  if p_op is null or p_op not in ('stock','ledger','in','out') then
    return jsonb_build_object('status',404,'body',jsonb_build_object('message','接口不存在')); end if;
  perform set_config('inventory.actor_id',a.owner_id::text,true);
  perform set_config('inventory.actor','智能体 #'||a.id||' · '||a.name,true);
  begin
    if not (p_op=any(a.grants)) then
      code:=403; body:=jsonb_build_object('message','未授权此操作');
    elsif p_op in ('stock','ledger') then
      if jsonb_typeof(p) is distinct from 'object' or p-array['itemId','keyword','before','limit']<>'{}' then
        raise exception '请核对查询字段'; end if;
      item:=(p->>'itemId')::bigint; cursor_id:=(p->>'before')::bigint;
      take_n:=inventory.whole(coalesce(p->>'limit','30'),1,100);
      query_text:=lower(btrim(coalesce(p->>'keyword','')));
      if length(query_text)>80 then raise exception '搜索词过长'; end if;
      if p_op='stock' then
        select coalesce(jsonb_agg(t order by id desc),'[]') into body from (
          select id,sku,name,category,unit,on_hand,reserved,available,revision,active,threshold
          from inventory.visible_items where
            (case when cardinality(a.item_ids)=0 then private_owner_id is null else id=any(a.item_ids) end)
            and (item is null or id=item) and (cursor_id is null or id<cursor_id)
            and position(query_text in lower(concat_ws(' ',name,sku,category)))>0 order by id desc limit take_n
        ) t;
      else
        select coalesce(jsonb_agg(t order by id desc),'[]') into body from (
          select m.id,m.created_at,m.item_id,m.sku,m.item_name,m.kind,m.delta,m.reserved_delta,m.balance,m.held,m.party,m.note,m.actor
          from inventory.movements m join inventory.visible_items i on i.id=m.item_id where
            (case when cardinality(a.item_ids)=0 then i.private_owner_id is null else i.id=any(a.item_ids) end)
            and (item is null or m.item_id=item) and (cursor_id is null or m.id<cursor_id)
            and position(query_text in lower(concat_ws(' ',m.item_name,m.sku,m.party,m.note)))>0 order by m.id desc limit take_n
        ) t;
      end if;
      info:=jsonb_strip_nulls(jsonb_build_object('itemId',item,'count',jsonb_array_length(body)));
      body:=jsonb_build_object('items',body,'nextBefore',case when jsonb_array_length(body)=take_n then body->-1->'id' end);
    else
      if jsonb_typeof(p) is distinct from 'object' or p-array['requestId','itemId','revision','quantity','party','note','kind']<>'{}'
        or not (p ?& array['requestId','itemId','revision','quantity','party','kind']) then raise exception '请核对出入库字段'; end if;
      rid:=(p->>'requestId')::uuid; item:=(p->>'itemId')::bigint;
      rev:=inventory.whole(p->>'revision',0,2147483647);
      q:=inventory.whole(p->>'quantity',1,100000);
      if rid is null or item is null or coalesce(btrim(p->>'party'),'')='' or jsonb_typeof(p->'party')<>'string'
        or length(p->>'party')>80 or length(p->>'note')>200 or (p ? 'note' and jsonb_typeof(p->'note')<>'string')
        or coalesce(p->>'kind','') not in ('PURCHASE','RETURN','OTHER_IN','USE','GIFT','SALE','DAMAGE','OTHER_OUT')
        or (p_op='in') is distinct from ((p->>'kind') in ('PURCHASE','RETURN','OTHER_IN')) then
        raise exception '请核对单号、出入库类型和来源或去向'; end if;
      info:=jsonb_build_object('itemId',item,'requestId',rid,'quantity',q,'kind',p->>'kind');
      select * into v from inventory.visible_items where id=item and
        (case when cardinality(a.item_ids)=0 then private_owner_id is null else id=any(a.item_ids) end);
      if not found then code:=403; body:=jsonb_build_object('message','不在授权范围内');
      else
        fingerprint_value:=encode(extensions.digest(p_op||p::text,'sha256'),'hex');
        select * into previous from inventory.agent_receipts where agent_id=a.id and request_id=rid;
        if found then
          if previous.fingerprint<>fingerprint_value then raise exception '业务单号已用于其他内容'; end if;
          body:=previous.result||jsonb_build_object('replayed',true);
        else
          if q>a.max_qty then raise exception '超出单笔数量上限'; end if;
          -- Locked agent row serializes duplicates. The internal UUID cannot collide with a user's request ID.
          movement:=inventory.change(a.owner_id,'/inventory/movements',p||jsonb_build_object('requestId',gen_random_uuid()));
          body:=jsonb_build_object('requestId',rid,'movementId',movement->'id','itemId',item,
            'name',movement->'item_name','delta',movement->'delta','balance',movement->'balance','replayed',false);
          insert into inventory.agent_receipts values(a.id,rid,fingerprint_value,body);
        end if;
        info:=info||jsonb_build_object('movementId',body->'movementId','replayed',body->'replayed');
      end if;
    end if;
  exception when raise_exception then code:=409; body:=jsonb_build_object('message',sqlerrm);
    when data_exception or integrity_constraint_violation then code:=400; body:=jsonb_build_object('message','字段格式错误');
  end;
  insert into inventory.agent_log(agent_id,operation,status,detail) values(a.id,p_op,code,info);
  return jsonb_build_object('status',code,'body',body);
end $$;
revoke all on function public.inventory_agent_rpc(text,text,jsonb) from public,anon,authenticated;
grant execute on function public.inventory_agent_rpc(text,text,jsonb) to service_role;
