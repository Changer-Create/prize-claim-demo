-- Separate unresolved prize labels from claimable records and physical inventory.
set local lock_timeout='5s';
create table inventory.pending_prizes (
  id bigint generated always as identity primary key,
  activity_id bigint not null references award_cloud.activities(id) on delete cascade,
  employee_name text not null check (employee_name=btrim(employee_name) and length(employee_name) between 1 and 100),
  employee_no text not null check (employee_no=btrim(employee_no) and length(employee_no) between 1 and 80),
  department text not null default '' check (length(department)<=120),
  prize_name text not null check (prize_name=btrim(prize_name) and length(prize_name) between 1 and 100),
  quantity integer not null check (quantity between 1 and 99999999),
  created_at timestamptz not null default now(),
  unique(activity_id,employee_no,prize_name)
);
alter table inventory.pending_prizes enable row level security;
revoke all on inventory.pending_prizes from public,anon,authenticated;
revoke all on sequence inventory.pending_prizes_id_seq from public,anon,authenticated;
grant select,insert,delete on inventory.pending_prizes to service_role;
grant usage,select on sequence inventory.pending_prizes_id_seq to service_role;

-- The event lock serializes staging and allocation with normal edits and closing.
create function inventory.stage_prizes(p_event bigint,p_rows jsonb,restoring boolean default false)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare v_status text; n integer;
begin
  select status into v_status from award_cloud.activities where id=p_event for update;
  if not found then raise exception '活动不存在'; end if;
  if not restoring and v_status='ENDED' then raise exception '已结束的活动不可修改名单'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) not between 1 and 10000 then
    raise exception '请填写 1 至 10000 条待分配记录';
  end if;
  if exists(select from jsonb_array_elements(p_rows) r where
    jsonb_typeof(r->'employee_no') is distinct from 'string' or jsonb_typeof(r->'employee_name') is distinct from 'string'
    or jsonb_typeof(r->'prize_name') is distinct from 'string' or coalesce(r->>'quantity','') !~ '^[1-9][0-9]{0,7}$')
  then raise exception '请核对工号、姓名、奖品名称和数量'; end if;
  if exists(select from jsonb_array_elements(p_rows) r join award_cloud.records w
     on w.activity_id=p_event and w.employee_no=btrim(r->>'employee_no') and lower(w.prize_name)=lower(btrim(r->>'prize_name')))
  then raise exception '已有同一工号和奖品的正式记录，请核对名单'; end if;
  insert into inventory.pending_prizes(activity_id,employee_name,employee_no,department,prize_name,quantity)
    select p_event,btrim(r->>'employee_name'),btrim(r->>'employee_no'),btrim(coalesce(r->>'department','')),
       btrim(r->>'prize_name'),(r->>'quantity')::int
      from jsonb_array_elements(p_rows) with ordinality t(r,idx) order by idx;
  get diagnostics n=row_count;
  return jsonb_build_object('imported',n);
end $$;

create function inventory.pending_list(p_event bigint)
returns jsonb language sql stable security invoker set search_path=pg_catalog,inventory,pg_temp as $$
  select coalesce(jsonb_agg(to_jsonb(p) order by p.id),'[]'::jsonb)
  from inventory.pending_prizes p where p.activity_id=p_event
$$;

-- A normal import must not silently double a staged award. Allocation removes the
-- selected rows inside the same transaction before calling the regular importer.
create function inventory.check_pending_duplicate()
returns trigger language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
begin
  if exists(select from inventory.pending_prizes p where p.activity_id=new.activity_id
    and p.employee_no=new.employee_no and lower(p.prize_name)=lower(new.prize_name)) then
    raise exception '同一工号和奖品已在待分配名单中，请从待分配记录选择库存';
  end if;
  return new;
end $$;
create trigger check_pending_duplicate before insert or update of activity_id,employee_no,prize_name
  on award_cloud.records for each row execute function inventory.check_pending_duplicate();

create function inventory.activity_list()
returns jsonb language sql stable security invoker set search_path=pg_catalog,inventory,pg_temp as $$
  with entries as (
    select activity_id,employee_no,status,quantity from award_cloud.records
    union all
    select activity_id,employee_no,'PENDING',quantity from inventory.pending_prizes
  ), totals as (
    select activity_id,count(distinct employee_no) winner_count,
      count(distinct employee_no) filter(where status='CLAIMED') claimed_count,
      sum(quantity) prize_total,sum(quantity) filter(where status='PENDING') pending_quantity
    from entries group by activity_id
  )
  select coalesce(jsonb_agg(to_jsonb(a)||jsonb_build_object('winner_count',coalesce(t.winner_count,0),
    'claimed_count',coalesce(t.claimed_count,0),'prize_total',coalesce(t.prize_total,0),
    'pending_quantity',coalesce(t.pending_quantity,0)) order by a.id desc),'[]')
    from award_cloud.activities a left join totals t on t.activity_id=a.id
$$;

-- One or more stock lines cover the exact selected quantity. No stock changes
-- happen on staging. All picks, item flags, records and holds commit together.
create function inventory.allocate_prizes(p_event bigint,p_body jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  selected_ids bigint[]; total bigint; v_status text; labels int; ids_count int;
  imports jsonb; i inventory.items; line record; reply jsonb;
begin
  select status into v_status from award_cloud.activities where id=p_event for update;
  if not found or v_status='ENDED' then raise exception '活动不存在或已经结束'; end if;
  if jsonb_typeof(p_body->'ids') is distinct from 'array' or jsonb_array_length(p_body->'ids') not between 1 and 10000
    or jsonb_typeof(p_body->'picks') is distinct from 'array' or jsonb_array_length(p_body->'picks') not between 1 and 30
  then raise exception '请选择待分配记录和实际物品'; end if;
  select array_agg(v::bigint) into selected_ids from jsonb_array_elements_text(p_body->'ids') v;
  select count(*),sum(quantity),count(distinct prize_name) into ids_count,total,labels
    from inventory.pending_prizes where activity_id=p_event and id=any(selected_ids);
  if ids_count<>cardinality(selected_ids) or labels<>1 then
    raise exception '待分配名单已变动或奖品名称不同，请刷新后重试'; end if;
  if exists(select from jsonb_array_elements(p_body->'picks') x where
     coalesce(x->>'itemId','') !~ '^[1-9][0-9]{0,17}$' or coalesce(x->>'quantity','') !~ '^[1-9][0-9]{0,7}$')
  then raise exception '请选择物品并填写正整数数量'; end if;
  if (select sum((x->>'quantity')::int)<>total or count(*)<>count(distinct (x->>'itemId')::bigint)
       from jsonb_array_elements(p_body->'picks') x)
  then raise exception '分配物品不能重复，合计须等于 % 份',total; end if;
  for line in select (x->>'itemId')::bigint as item_id,(x->>'quantity')::int as qty,
                     (x->>'revision')::integer as rev, x->'enablePrize' as enable
                from jsonb_array_elements(p_body->'picks') x order by item_id loop
    select * into i from inventory.items where id=line.item_id for no key update;
    if not found or not i.active or i.revision is distinct from line.rev then
      raise exception '物品已变动，请刷新库存后重试'; end if;
    if i.available<line.qty then raise exception '“%”可用数量不足，请调整分配',i.name; end if;
    if not i.for_prize then
      if line.enable is distinct from 'true'::jsonb then raise exception '请确认将“%”设为可作奖品',i.name; end if;
      perform inventory.put_item(to_jsonb(i)||jsonb_build_object('for_prize',true),i.id);
    end if;
  end loop;
  -- Intersect the quantity ranges in winner order and the manager's chosen SKU
  -- order. A multi-unit win can straddle a boundary without losing a unit.
  with demand as (
    select p.*,sum(p.quantity) over(order by p.id) as hi from inventory.pending_prizes p
    where p.activity_id=p_event and p.id=any(selected_ids)
  ), supply as (
    select x.ord,it.name,(x.v->>'quantity')::int as qty,
      sum((x.v->>'quantity')::int) over(order by x.ord) as hi
    from jsonb_array_elements(p_body->'picks') with ordinality x(v,ord)
      join inventory.items it on it.id=(x.v->>'itemId')::bigint
  )
  select jsonb_agg(jsonb_build_object('employeeName',d.employee_name,'employeeNo',d.employee_no,
     'department',d.department,'prizeName',s.name,'quantity',least(d.hi,s.hi)-greatest(d.hi-d.quantity,s.hi-s.qty))
     order by d.id,s.ord) into imports from demand d join supply s
    on d.hi>s.hi-s.qty and s.hi>d.hi-d.quantity;
  if (select sum((v->>'quantity')::integer) from jsonb_array_elements(imports) v) is distinct from total then
    raise exception '分配数量不一致'; end if;
  delete from inventory.pending_prizes where activity_id=p_event and id=any(selected_ids);
  reply:=inventory.edit_winners(p_event,'POST',jsonb_build_object('rows',imports),null,true);
  return reply||jsonb_build_object('allocated',total);
end $$;

revoke all on function inventory.stage_prizes(bigint,jsonb,boolean),inventory.pending_list(bigint),
  inventory.activity_list(),inventory.check_pending_duplicate(),inventory.allocate_prizes(bigint,jsonb)
  from public,anon,authenticated;
grant execute on function inventory.stage_prizes(bigint,jsonb,boolean),inventory.pending_list(bigint),
  inventory.activity_list(),inventory.check_pending_duplicate(),inventory.allocate_prizes(bigint,jsonb)
  to service_role;

-- Preserve the existing session, staff restrictions and public action allowlist.
create or replace function award_cloud.prize_cloud_dispatch(p_method text,p_path text,p_body jsonb default '{}',p_session text default '',p_ip text default '')
returns jsonb language plpgsql security invoker set search_path=pg_catalog,award_cloud,extensions,pg_temp as $$
declare
  u award_cloud.users; answer jsonb; event_id bigint; a award_cloud.activities;
  is_ticket boolean; is_public boolean; response jsonb;
begin
  if p_path='/health' and p_method='GET' then
    return jsonb_build_object('status',200,'body',jsonb_build_object('ok',true,'version','3.1.0-inventory'));
  end if;
  if (p_path='/auth/login' and p_method='POST')
    or (p_path ~ '^/cards/public/([a-f0-9]{48}|default)$' and p_method='GET')
    or (p_path ~ '^/cards/public/([a-f0-9]{48}|default)/query$' and p_method='POST') then
    return award_cloud.prize_v2_dispatch(p_method,p_path,p_body,p_session,p_ip);
  end if;
  if not award_cloud.allowed('inventory:'||coalesce(p_ip,''),180) then
    return jsonb_build_object('status',429,'body',jsonb_build_object('message','请求过于频繁，请稍后重试'));
  end if;
  is_ticket:=(p_method='GET' and p_path ~ '^/(public/(batches|claim)|claims|claim-batches)/[a-f0-9]{48}$')
    or (p_method='POST' and p_path ~ '^/(claims|claim-batches)/[a-f0-9]{48}/confirm$');
  is_public:=p_path like '/public/%' or (p_path ~ '^/activities/public/[a-f0-9]{48}$' and p_method='GET');
  if not is_public then
    select us.* into u from award_cloud.users us join award_cloud.sessions s on s.user_id=us.id
      where s.token_hash=encode(digest(p_session,'sha256'),'hex') and s.expires_at>now() and s.version=us.token_version;
    if not found then return jsonb_build_object('status',401,'body',jsonb_build_object('message','请重新登录')); end if;
    if p_path='/auth/logout' and p_method='POST' then
      delete from award_cloud.sessions where token_hash=encode(digest(p_session,'sha256'),'hex');
      return jsonb_build_object('status',200,'body','{}'::jsonb);
    end if;
    if u.role='STAFF' and not is_ticket then
      return jsonb_build_object('status',403,'body',jsonb_build_object('message','仅管理员可进行此操作')); end if;
    perform set_config('inventory.actor_id',u.id::text,true);
    perform set_config('inventory.actor',u.display_name,true);
  end if;
  begin
    if is_ticket then
      answer:=inventory.ticket(p_path,p_method,p_body,u.display_name);
    elsif p_method='POST' and p_path in ('/public/global-query','/public/query','/public/proxy-query','/public/proxy-query-batch',
        '/public/global-proxy-query-batch','/public/claim-batches','/public/global-claim-batches') then
      if not award_cloud.allowed('lookup:'||coalesce(p_ip,''),60) then
        return jsonb_build_object('status',429,'body',jsonb_build_object('message','查询过于频繁，请稍后再试')); end if;
      answer:=inventory.public_action(p_path,p_body);
    elsif p_path ~ '^/activities/public/[a-f0-9]{48}$' and p_method='GET' then
      return award_cloud.prize_v2_dispatch(p_method,p_path,p_body,p_session,p_ip);
    elsif is_public then
      return jsonb_build_object('status',404,'body',jsonb_build_object('message','入口不存在'));
    elsif p_method='GET' and p_path='/inventory/overview' then
      answer:=inventory.overview();
    elsif p_method='GET' and p_path ~ '^/inventory/items/[0-9]+$' then
      answer:=inventory.item_detail(split_part(p_path,'/',4)::bigint);
    elsif p_method='POST' and p_path='/inventory/ledger' then
      answer:=inventory.read_ledger(p_body);
    elsif (p_method='POST' and p_path in ('/inventory/items','/inventory/movements','/inventory/import'))
        or (p_method='PUT' and p_path ~ '^/inventory/items/[0-9]+$') then
      answer:=inventory.change(u.id,p_path,p_body);
    elsif p_method='GET' and p_path='/activities' then
      answer:=inventory.activity_list();
    elsif p_method='GET' and p_path ~ '^/activities/[0-9]+/roster$' then
      event_id:=split_part(p_path,'/',3)::bigint;
      if not exists(select from award_cloud.activities where id=event_id) then raise exception '活动不存在'; end if;
      select jsonb_build_object('records',award_cloud.rows_for(event_id),'pending',inventory.pending_list(event_id)) into answer;
    elsif p_method='POST' and p_path ~ '^/activities/[0-9]+/allocate$' then
      answer:=inventory.allocate_prizes(split_part(p_path,'/',3)::bigint,p_body);
    elsif p_method='POST' and p_path ~ '^/activities/[0-9]+/pending$' then
      answer:=inventory.stage_prizes(split_part(p_path,'/',3)::bigint,p_body->'rows');
    elsif p_method='DELETE' and p_path ~ '^/activities/[0-9]+/pending/[0-9]+$' then
      event_id:=split_part(p_path,'/',3)::bigint;
      select * into a from award_cloud.activities where id=event_id for update;
      if not found or a.status='ENDED' then raise exception '活动不存在或已结束'; end if;
      delete from inventory.pending_prizes where activity_id=event_id and id=split_part(p_path,'/',5)::bigint;
      if not found then raise exception '名单已变动，请刷新后重试'; end if;
      answer:='{}';
    elsif p_method='GET' and p_path ~ '^/activities/[0-9]+/dashboard$' then
      event_id:=split_part(p_path,'/',3)::bigint;
      response:=award_cloud.prize_v2_dispatch(p_method,p_path,p_body,p_session,p_ip);
      if (response->>'status')::int<>200 then return response; end if;
      select jsonb_set(response->'body','{stats}',(response->'body'->'stats')||
        jsonb_build_object('winner_count',x->'winner_count','prize_total',x->'prize_total',
          'pending_quantity',x->'pending_quantity')) into answer
        from jsonb_array_elements(inventory.activity_list()) x where (x->>'id')::bigint=event_id;
    elsif p_method='POST' and p_path='/activities/package-import' then
      if p_body->'package'->>'format'='cloud-giftpkg-v3-pending' then
        answer:=inventory.import_event((p_body->'package')||jsonb_build_object('format','cloud-giftpkg-v3'));
        perform inventory.stage_prizes((answer->>'id')::bigint,p_body->'package'->'pending',true);
      else
        if p_body->'package' ? 'pending' then raise exception '请核对活动包中的待分配名单版本'; end if;
        answer:=inventory.import_event(p_body->'package');
      end if;
    elsif (p_method='POST' and p_path ~ '^/activities/[0-9]+/(records|import)$')
      or (p_method in ('PUT','DELETE') and p_path ~ '^/activities/[0-9]+/records/[0-9]+$') then
      answer:=inventory.edit_winners(split_part(p_path,'/',3)::bigint,p_method,p_body,nullif(split_part(p_path,'/',5),'')::bigint,
        p_path like '%/import');
    elsif p_path ~ '^/activities/[0-9]+$' and p_method in ('PUT','DELETE') then
      event_id:=split_part(p_path,'/',3)::bigint;
      select * into a from award_cloud.activities where id=event_id for update;
      if not found then raise exception '活动不存在'; end if;
      if p_method='DELETE' then
        if exists(select from award_cloud.records where activity_id=event_id and status='CLAIMED') then
          raise exception '已有领取记录，请将活动设为已结束以保留凭证'; end if;
        perform inventory.sync_event(event_id,a.status,'ENDED');
        update award_cloud.batches b set invalidated=true where b.status='WAITING' and exists(
          select from award_cloud.batch_items bi join award_cloud.records r on r.id=bi.record_id
          where bi.batch_id=b.id and r.activity_id=event_id);
        delete from award_cloud.activities where id=event_id; answer:='{}';
      else
        response:=award_cloud.prize_v2_dispatch(p_method,p_path,p_body,p_session,p_ip);
        if (response->>'status')::int<>200 then return response; end if;
        answer:=response->'body';
        if (answer->>'status')<>a.status then perform inventory.sync_event(event_id,a.status,answer->>'status'); end if;
      end if;
    elsif p_path ~ '^/activities/[0-9]+/package$' and p_method='GET' then
      event_id:=split_part(p_path,'/',3)::bigint;
      response:=award_cloud.prize_v2_dispatch(p_method,p_path,p_body,p_session,p_ip);
      if (response->>'status')::int<>200 then return response; end if;
      answer:=(response->'body')||jsonb_build_object('format','cloud-giftpkg-v3','batches',(
        select coalesce(jsonb_agg(to_jsonb(b)-'batch_token'),'[]') from award_cloud.batches b
        where b.status='COMPLETED' and exists(select from award_cloud.logs l join award_cloud.records r on r.id=l.record_id
          where r.activity_id=event_id and l.claim_batch_id=b.id)));
      if exists(select from inventory.pending_prizes where activity_id=event_id) then
        answer:=answer||jsonb_build_object('format','cloud-giftpkg-v3-pending','pending',inventory.pending_list(event_id));
      end if;
    elsif p_method='GET' and p_path ~ '^/activities/[0-9]+/stocks$' then
      event_id:=split_part(p_path,'/',3)::bigint;
      select coalesce(jsonb_agg(to_jsonb(s)||jsonb_build_object('sku',i.sku,'unit',i.unit,'on_hand',i.on_hand,
        'available',i.available,'reserved_here',case when ac.status='ENDED' then 0 else s.remaining_quantity end)
        order by s.id),'[]') into answer from award_cloud.stocks s join inventory.items i on i.name=s.prize_name
        join award_cloud.activities ac on ac.id=s.activity_id where s.activity_id=event_id;
    elsif p_path ~ '^/activities/[0-9]+/stocks' then
      raise exception '请到物品库存办理出入库，活动预留随名单自动调整';
    elsif (p_method in ('GET','POST') and p_path in ('/users','/cards/batches'))
      or (p_method='POST' and p_path='/activities')
      or (p_method='GET' and (p_path in ('/cards/query-logs','/global-claim/qrcode')
        or p_path ~ '^/cards/batches/[0-9]+/(records|qr)$'
        or p_path ~ '^/activities/[0-9]+/(qrcode|records|winners|export|claims)$'))
      or (p_method='POST' and p_path ~ '^/cards/batches/[0-9]+/qr$')
      or (p_method='PATCH' and p_path ~ '^/cards/batches/[0-9]+$')
      or (p_method in ('PUT','DELETE') and p_path ~ '^/users/[0-9]+$')
      or (p_method='PUT' and p_path='/account') then
      return award_cloud.prize_v2_dispatch(p_method,p_path,p_body,p_session,p_ip);
    else
      return jsonb_build_object('status',404,'body',jsonb_build_object('message','接口不存在'));
    end if;
    return jsonb_build_object('status',200,'body',coalesce(answer,'{}'));
  exception
    when unique_violation then return jsonb_build_object('status',409,'body',jsonb_build_object('message','物品名称、编码或中奖记录重复，整笔操作已取消'));
    when raise_exception then return jsonb_build_object('status',409,'body',jsonb_build_object('message',sqlerrm));
    when check_violation or not_null_violation or invalid_text_representation or numeric_value_out_of_range
      or invalid_datetime_format or datetime_field_overflow or invalid_parameter_value or foreign_key_violation then
      return jsonb_build_object('status',400,'body',jsonb_build_object('message','请核对输入内容、数据长度和数量，整笔操作已取消'));
    when deadlock_detected or lock_not_available then
      return jsonb_build_object('status',409,'body',jsonb_build_object('message','库存正在由其他人操作，请刷新重试'));
  end;
end $$;
revoke all on function award_cloud.prize_cloud_dispatch(text,text,jsonb,text,text) from public,anon,authenticated;
grant execute on function award_cloud.prize_cloud_dispatch(text,text,jsonb,text,text) to service_role;
