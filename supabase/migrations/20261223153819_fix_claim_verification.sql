-- Confirm single-ticket proxy authority under the same event lock as redemption.
-- Only the staff API can classify an opaque code or read verification metadata.
-- No changes to existing activities, tickets, reservations, or claim logs.
set local lock_timeout='5s';

create or replace function inventory.ticket(p_path text,p_method text,p jsonb,staff text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,award_cloud,pg_temp as $$
declare
  is_public boolean:=p_path like '/public/%';
  is_batch boolean:=p_path like '/claim-batches/%' or p_path like '/public/batches/%';
  token_value text:=split_part(p_path,'/',case when is_public then 4 else 3 end);
  b award_cloud.batches; r award_cloud.records; ids bigint[]; response jsonb; receiver text; emp_no text;
  proxy_enabled boolean;
begin
  if is_batch then
    select * into b from award_cloud.batches where batch_token=token_value;
    if not found or b.invalidated then raise exception '凭证无效或名单有变更，请重新生成'; end if;
    select array_agg(bi.record_id order by bi.record_id) into ids from award_cloud.batch_items bi where bi.batch_id=b.id;
    if p_method='POST' and not is_public then
      return award_cloud.finish(ids,b.receiver_name,b.receiver_employee_no,staff,coalesce(p->>'remark',''),b.id);
    end if;
    if b.status='WAITING' and b.pickup_department is not null then
      perform inventory.check_pickup(b.activity_id,b.receiver_name,b.receiver_employee_no,b.pickup_department,ids);
    elsif b.status='WAITING' and exists(select from award_cloud.records rec join award_cloud.activities ac on ac.id=rec.activity_id
      where rec.id=any(ids) and (rec.status<>'WAITING' or ac.status<>'ACTIVE'
        or (b.activity_id is not null and ac.claim_mode<>b.claim_mode)
        or (ac.allow_relaxed_proxy<>1 and (rec.employee_no<>b.receiver_employee_no or rec.employee_name<>b.receiver_name)))) then
      raise exception '部分奖品已领取或活动有调整，请重新查询';
    end if;
    select jsonb_agg(jsonb_build_object('id',rec.id,'activity_name',ac.name,'employee_name',rec.employee_name,
      'employee_no',case when is_public and b.pickup_department is not null then inventory.mask_employee_no(rec.employee_no)
        else rec.employee_no end,'department',case when not is_public then rec.department else b.pickup_department end,'prize_name',rec.prize_name,'quantity',rec.quantity,'unit',i.unit,'status',rec.status)
      order by rec.id) into response from award_cloud.records rec join award_cloud.activities ac on ac.id=rec.activity_id
      join inventory.items i on i.id=rec.item_id where rec.id=any(ids);
    return (case when is_public and b.pickup_department is not null then
        to_jsonb(b)||jsonb_build_object('receiver_employee_no',inventory.mask_employee_no(b.receiver_employee_no)) else to_jsonb(b) end)
      ||jsonb_build_object('records',response,'activity_name',coalesce((select name from award_cloud.activities where id=b.activity_id),'跨活动领奖'),
      'is_global',case when b.activity_id is null then 1 else 0 end)
      ||case when not is_public and b.status='COMPLETED' then
        jsonb_build_object('staff_name',(select l.staff_name from award_cloud.logs l
          where l.record_id=ids[1] and l.claim_batch_id=b.id)) else '{}'::jsonb end;
  end if;
  select * into r from award_cloud.records where claim_token=token_value;
  if not found then raise exception '领取凭证无效或已更新'; end if;
  if p_method='POST' and not is_public then
    select a.allow_relaxed_proxy=1 into proxy_enabled
      from award_cloud.activities a where a.id=r.activity_id for update;
    if not found then raise exception '活动有变更，请重新查询'; end if;
    select * into r from award_cloud.records where claim_token=token_value for update;
    if not found then raise exception '名单有变更，请重新查询'; end if;
    if r.status='CLAIMED' then raise exception '该奖品已核销，请勿重复发放'; end if;
    if coalesce(p->>'claimType','SELF')='SELF' then
      receiver:=r.employee_name; emp_no:=r.employee_no;
      if coalesce(nullif(btrim(p->>'actualReceiver'),''),receiver)<>receiver
        or coalesce(nullif(btrim(p->>'actualReceiverNo'),''),emp_no)<>emp_no then
        raise exception '本人领取信息与中奖人不符，请重新核对'; end if;
    elsif p->>'claimType'='PROXY' then
      if proxy_enabled is not true then raise exception '本场已关闭宽松代领，单笔码仅限本人领取'; end if;
      receiver:=btrim(p->>'actualReceiver'); emp_no:=btrim(p->>'actualReceiverNo');
    else
      raise exception '领取方式无效，请重新核对';
    end if;
    perform award_cloud.finish(array[r.id],receiver,emp_no,staff,coalesce(p->>'remark',''));
  end if;
  select jsonb_build_object('id',rec.id,'employee_name',rec.employee_name,'employee_no',rec.employee_no,
    'activity_name',a.name,'activity_status',a.status,'claim_mode',a.claim_mode,'prize_name',rec.prize_name,'quantity',rec.quantity,'unit',i.unit,
    'status',rec.status,'claim_token',rec.claim_token,'claimed_time',rec.claimed_time)
    ||case when is_public then '{}'::jsonb else jsonb_build_object('department',rec.department,
       'allow_relaxed_proxy',a.allow_relaxed_proxy,'allow_department_proxy',a.allow_department_proxy,
       'staff_name',l.staff_name,'created_time',l.created_time,'claim_type',l.claim_type) end into response
  from award_cloud.records rec join award_cloud.activities a on a.id=rec.activity_id
  join inventory.items i on i.id=rec.item_id left join award_cloud.logs l on l.record_id=rec.id where rec.claim_token=token_value;
  if response is null then raise exception '领取凭证已更新'; end if;
  return response;
end $$;

revoke all on function inventory.ticket(text,text,jsonb,text) from public,anon,authenticated;
grant execute on function inventory.ticket(text,text,jsonb,text) to service_role;

create or replace function award_cloud.prize_cloud_dispatch(p_method text,p_path text,p_body jsonb default '{}',p_session text default '',p_ip text default '')
returns jsonb language plpgsql security invoker set search_path=pg_catalog,award_cloud,extensions,pg_temp as $$
declare
  u award_cloud.users; answer jsonb; event_id bigint; a award_cloud.activities;
  is_ticket boolean; is_public boolean; response jsonb;
  code_token text; single_match boolean; batch_match boolean;
begin
  if p_path='/health' and p_method='GET' then
    return jsonb_build_object('status',200,'body',jsonb_build_object('ok',true,'version','3.2.1-inventory'));
  end if;
  if (p_path='/auth/login' and p_method='POST')
    or (p_path ~ '^/cards/public/([a-f0-9]{48}|default)$' and p_method='GET')
    or (p_path ~ '^/cards/public/([a-f0-9]{48}|default)/query$' and p_method='POST') then
    return award_cloud.prize_v2_dispatch(p_method,p_path,p_body,p_session,p_ip);
  end if;
  if not award_cloud.allowed('inventory:'||coalesce(p_ip,''),180) then
    return jsonb_build_object('status',429,'body',jsonb_build_object('message','请求过于频繁，请稍后重试'));
  end if;
  is_ticket:=(p_method='GET' and p_path ~ '^/(public/(batches|claim)|claims|claim-batches|claim-codes)/[a-f0-9]{48}$')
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
    if is_ticket and p_path like '/claim-codes/%' then
      -- The two unique constraints are independent. Never guess on collision.
      code_token:=split_part(p_path,'/',3);
      select exists(select from award_cloud.records where claim_token=code_token),
             exists(select from award_cloud.batches where batch_token=code_token)
        into single_match,batch_match;
      if not single_match and not batch_match then raise exception '未找到该凭证，请核对凭证码或重新扫码'; end if;
      if single_match and batch_match then raise exception '无法区分凭证类型，请使用完整链接或二维码'; end if;
      answer:=jsonb_build_object('kind',case when batch_match then 'batch' else 'claim' end);
    elsif is_ticket then
      answer:=inventory.ticket(p_path,p_method,p_body,u.display_name);
    elsif p_method='POST' and p_path in ('/public/global-query','/public/query','/public/proxy-query','/public/proxy-query-batch',
        '/public/global-proxy-query-batch','/public/claim-batches','/public/global-claim-batches',
        '/public/department-list','/public/department-batches') then
      if not award_cloud.allowed('lookup:'||coalesce(p_ip,''),60) then
        return jsonb_build_object('status',429,'body',jsonb_build_object('message','查询过于频繁，请稍后再试')); end if;
      if p_path in ('/public/department-list','/public/department-batches') then
        answer:=inventory.department_pickup(p_body,p_path='/public/department-batches');
      else
        answer:=inventory.public_action(p_path,p_body);
        if p_path in ('/public/query','/public/global-query') then
          answer:=answer||jsonb_build_object('pickupOptions',inventory.pickup_options(p_body,p_path='/public/global-query'),
            'canRelaxedProxy',exists(select from award_cloud.activities ac where ac.status='ACTIVE' and ac.allow_relaxed_proxy=1
              and (p_path='/public/global-query' or ac.public_token=p_body->>'activityToken')));
        end if;
      end if;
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
    elsif p_method='POST' and p_path ~ '^/activities/[0-9]+/departments$' then
      answer:=inventory.set_departments(split_part(p_path,'/',3)::bigint,p_body->'rows');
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
    elsif p_method='POST' and p_path='/activities' then
      response:=award_cloud.prize_v2_dispatch(p_method,p_path,p_body,p_session,p_ip);
      if (response->>'status')::int<>200 then return response; end if;
      answer:=response->'body';
      if p_body ? 'allow_department_proxy' then
        update award_cloud.activities ac set allow_department_proxy=(p_body->>'allow_department_proxy')::boolean
          where ac.id=(answer->>'id')::bigint returning to_jsonb(ac) into answer;
      end if;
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
        if p_body ? 'allow_department_proxy' then
          update award_cloud.activities ac set allow_department_proxy=(p_body->>'allow_department_proxy')::boolean
            where ac.id=event_id returning to_jsonb(ac) into answer;
        end if;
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
    elsif p_method='GET' and p_path ~ '^/activities/[0-9]+/claims$' then
      event_id:=split_part(p_path,'/',3)::bigint;
      select coalesce(jsonb_agg(x||jsonb_build_object('pickup_department',b.pickup_department)
        order by (x->>'id')::bigint desc),'[]') into answer
      from jsonb_array_elements(award_cloud.rows_for(event_id)) x left join award_cloud.batches b
        on b.id=(x->>'claim_batch_id')::bigint where x->>'status'='CLAIMED';
    elsif p_method='GET' and p_path ~ '^/activities/[0-9]+/stocks$' then
      event_id:=split_part(p_path,'/',3)::bigint;
      select coalesce(jsonb_agg(to_jsonb(s)||jsonb_build_object('sku',i.sku,'unit',i.unit,'on_hand',i.on_hand,
        'available',i.available,'reserved_here',case when ac.status='ENDED' then 0 else s.remaining_quantity end)
        order by s.id),'[]') into answer from award_cloud.stocks s join inventory.items i on i.name=s.prize_name
        join award_cloud.activities ac on ac.id=s.activity_id where s.activity_id=event_id;
    elsif p_path ~ '^/activities/[0-9]+/stocks' then
      raise exception '请到物品库存办理出入库，活动预留随名单自动调整';
    elsif (p_method in ('GET','POST') and p_path in ('/users','/cards/batches'))
      or (p_method='GET' and (p_path in ('/cards/query-logs','/global-claim/qrcode')
        or p_path ~ '^/cards/batches/[0-9]+/(records|qr)$'
        or p_path ~ '^/activities/[0-9]+/(qrcode|records|winners|export)$'))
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
