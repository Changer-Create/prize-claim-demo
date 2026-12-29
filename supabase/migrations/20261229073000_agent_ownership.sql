set local lock_timeout='5s';

alter table award_cloud.users add column disabled boolean not null default false,
  add constraint super_admin_enabled check (role<>'SUPER_ADMIN' or not disabled);
-- Keep audit history when the account disappears. A reused username cannot inherit a key.
alter table inventory.agents drop constraint agents_owner_id_fkey,
  alter column owner_id drop not null,
  add constraint agents_owner_id_fkey foreign key(owner_id) references award_cloud.users(id) on delete set null,
  add column former_owner text,
  add constraint agent_has_owner check (owner_id is not null or (former_owner is not null and revoked_at is not null));
create index agents_by_owner on inventory.agents(owner_id,id desc);

create function inventory.invalidate_owner_agents() returns trigger
language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare reason text;
begin
  if tg_op='DELETE' then
    reason:='owner_deleted';
    update inventory.agents set former_owner=old.display_name||' @'||old.username||' #'||old.id where owner_id=old.id;
  else
    if new.disabled is distinct from old.disabled then
      new.token_version:=old.token_version+1;
    end if;
    if new.disabled and not old.disabled then reason:='owner_disabled';
    elsif old.role is distinct from new.role and old.role in ('ADMIN','SUPER_ADMIN') then reason:='owner_role';
    else return new; end if;
  end if;
  with revoked as (
    update inventory.agents set revoked_at=clock_timestamp(),revision=revision+1
      where owner_id=old.id and revoked_at is null returning id
  )
  insert into inventory.agent_log(agent_id,operation,status,detail)
    select id,reason,200,jsonb_build_object('ownerId',old.id,'owner',old.display_name,
      'operator',nullif(current_setting('inventory.actor',true),'')) from revoked;
  if tg_op='DELETE' then return old; end if;
  return new;
end $$;
revoke all on function inventory.invalidate_owner_agents() from public,anon,authenticated;
grant execute on function inventory.invalidate_owner_agents() to service_role;
create trigger agent_owner_lifecycle before delete or update of role,disabled on award_cloud.users
  for each row execute function inventory.invalidate_owner_agents();

-- Retain existing login checks. Disabling bumps the account version so all old sessions stop working.
do $$
declare src text; anchor text;
begin
  src:=pg_get_functiondef('award_cloud.prize_v2_dispatch(text,text,jsonb,text,text)'::regprocedure);
  if strpos(src,'select * into u from users where username=btrim(p_body->>''username'');')=0
    or strpos(src,'select id,username,role,display_name from users')=0 then raise exception 'Unexpected account dispatcher'; end if;
  src:=replace(src,'select * into u from users where username=btrim(p_body->>''username'');',
    'select * into u from users where username=btrim(p_body->>''username'') and not disabled;');
  execute replace(src,'select id,username,role,display_name from users','select id,username,role,display_name,disabled from users');
  src:=pg_get_functiondef('award_cloud.dispatch_before_reconciliation(text,text,jsonb,text,text)'::regprocedure);
  anchor:=$a$elsif p_method='POST' and p_path='/inventory/agents' then
      if u.role is distinct from 'SUPER_ADMIN' then
        return jsonb_build_object('status',403,'body',jsonb_build_object('message','仅超级管理员可管理智能体'));
      end if;
      answer:=inventory.manage_agents(u.id,p_body);$a$;
  if strpos(src,anchor)=0 then raise exception 'Unexpected agent dispatcher'; end if;
  execute replace(src,anchor,$b$elsif p_method='POST' and p_path='/inventory/account-status' then
      if u.role is distinct from 'SUPER_ADMIN' then
        return jsonb_build_object('status',403,'body',jsonb_build_object('message','仅超级管理员可管理账号'));
      end if;
      if jsonb_typeof(p_body->'disabled') is distinct from 'boolean' then raise exception '账号状态无效'; end if;
      update award_cloud.users set disabled=(p_body->>'disabled')::boolean
        where id=(p_body->>'id')::bigint and role<>'SUPER_ADMIN' and disabled<>(p_body->>'disabled')::boolean;
      if not found then raise exception '账号状态已经变化或不支持该操作'; end if;
      answer:=jsonb_build_object('ok',true);
    elsif p_method='POST' and p_path='/inventory/agents' then
      if u.role not in ('SUPER_ADMIN','ADMIN') then
        return jsonb_build_object('status',403,'body',jsonb_build_object('message','需要管理员权限'));
      end if;
      answer:=inventory.manage_agents(u.id,p_body);$b$);
end $$;

create or replace function inventory.manage_agents(uid bigint,p jsonb) returns jsonb
language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  manager award_cloud.users; supervisor boolean;
  op text:=p->>'action'; a inventory.agents; secret text; rights text[]; ids bigint[]; cap int;
  title text:=btrim(p->>'name'); days int; before_id bigint:=(p->>'before')::bigint;
begin
  select * into manager from award_cloud.users where id=uid and role in ('SUPER_ADMIN','ADMIN') and not disabled for share;
  if not found then raise exception '无管理权限'; end if;
  supervisor:=manager.role='SUPER_ADMIN';
  if op='list' then
    return jsonb_build_object('agents',coalesce((select jsonb_agg(to_jsonb(t) order by t.id desc) from (
      select g.id,g.name,g.suffix,g.grants,g.item_ids,g.max_qty,g.created_at,g.expires_at,g.revoked_at,g.revision,
        g.owner_id,coalesce(u.display_name||' @'||u.username,g.former_owner) as owner_name,
        coalesce(g.owner_id=uid,false) as mine,u.role as owner_role
      from inventory.agents g left join award_cloud.users u on u.id=g.owner_id
      where supervisor or g.owner_id=uid) t),'[]'));
  elsif op='logs' then
    return jsonb_build_object('logs',coalesce((select jsonb_agg(t order by t.id desc) from (
      select l.*,g.name,coalesce(u.display_name||' @'||u.username,g.former_owner) as owner_name
      from inventory.agent_log l join inventory.agents g on g.id=l.agent_id
      left join award_cloud.users u on u.id=g.owner_id
      where (supervisor or g.owner_id=uid) and (before_id is null or l.id<before_id)
        and (p->>'id' is null or g.id=(p->>'id')::bigint)
      order by l.id desc limit 50) t),'[]'));
  end if;
  if op is null or op not in ('create','edit','rotate','revoke') then raise exception '不支持此操作'; end if;
  if op<>'create' then
    select * into a from inventory.agents where id=(p->>'id')::bigint and revoked_at is null
      and (owner_id=uid or (supervisor and op in ('edit','revoke'))) for update;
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
      select count(*) from inventory.items where id=any(ids) and (private_owner_id is null or (supervisor and private_owner_id=uid and coalesce(a.owner_id,uid)=uid))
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
    values(a.id,op,200,jsonb_build_object('admin',uid,'operator',manager.display_name,'name',a.name,'grants',a.grants,'itemIds',a.item_ids,'maxQty',a.max_qty,'expiresAt',a.expires_at));
  return jsonb_strip_nulls(jsonb_build_object('id',a.id,'key',secret));
end $$;
revoke all on function inventory.manage_agents(bigint,jsonb) from public,anon,authenticated;
grant execute on function inventory.manage_agents(bigint,jsonb) to service_role;

-- Only the Edge Function may invoke this RPC. It passes a digest, never the bearer secret.
create or replace function public.inventory_agent_rpc(p_hash text,p_op text,p jsonb) returns jsonb
language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  principal award_cloud.users; a inventory.agents; code int:=200; body jsonb; info jsonb:='{}'; query_text text;
  item bigint; cursor_id bigint; take_n int; v inventory.items; q int; rid uuid;
  previous inventory.agent_receipts; fingerprint_value text; movement jsonb; rev int;
begin
  -- Lock the account before the key, in the same order as role change and deletion.
  select u.* into principal from award_cloud.users u join inventory.agents g on u.id=g.owner_id
    where g.key_hash=p_hash and g.revoked_at is null and g.expires_at>clock_timestamp()
      and not u.disabled and u.role in ('SUPER_ADMIN','ADMIN') for share of u;
  select * into a from inventory.agents where owner_id=principal.id and key_hash=p_hash and revoked_at is null for update;
  if not found or a.expires_at<=clock_timestamp() then
    return jsonb_build_object('status',401,'body',jsonb_build_object('message','密钥无效、已过期或已停用')); end if;
  if not award_cloud.allowed('agent:'||a.id,120) then
    return jsonb_build_object('status',429,'body',jsonb_build_object('message','请求过于频繁')); end if;
  if p_op='capabilities' then
    return jsonb_build_object('status',200,'body',jsonb_build_object('permissions',a.grants,'maxQty',a.max_qty)); end if;
  if p_op is null or p_op not in ('stock','ledger','in','out') then
    return jsonb_build_object('status',404,'body',jsonb_build_object('message','接口不存在')); end if;
  perform set_config('inventory.actor_id',a.owner_id::text,true);
  perform set_config('inventory.actor',principal.display_name||' @'||principal.username||' · 智能体 #'||a.id||' · '||a.name,true);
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
  insert into inventory.agent_log(agent_id,operation,status,detail) values(a.id,p_op,code,
    info||jsonb_build_object('operator',principal.display_name,'agent',a.name,'ownerId',principal.id));
  return jsonb_build_object('status',code,'body',body);
end $$;
revoke all on function public.inventory_agent_rpc(text,text,jsonb) from public,anon,authenticated;
grant execute on function public.inventory_agent_rpc(text,text,jsonb) to service_role;
