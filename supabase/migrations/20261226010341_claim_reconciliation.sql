-- No historical rows are rewritten. The activity lock serializes roster changes.
set local lock_timeout='5s';

create function inventory.check_winner_identity() returns trigger
language plpgsql security invoker set search_path=pg_catalog,pg_temp as $$
declare formal boolean := tg_table_schema='award_cloud';
begin
  -- Restore historic spelling unchanged; subsequent claims must pass the checks.
  if tg_op='INSERT' and current_setting('inventory.restoring_roster',true)='yes' then return new; end if;
  if tg_op='UPDATE' and formal then
    if new.status='WAITING' and old.status='CLAIMED' then return new; end if;
  end if;
  perform id from award_cloud.activities where id=new.activity_id for update;
  if exists(select from award_cloud.records where activity_id=new.activity_id
      and employee_no=new.employee_no and employee_name<>new.employee_name
      and (not formal or id<>new.id))
    or exists(select from inventory.pending_prizes where activity_id=new.activity_id
      and employee_no=new.employee_no and employee_name<>new.employee_name
      and (formal or id<>new.id)) then
    raise exception '工号 % 对应不同姓名，请核对正式和待分配名单',new.employee_no;
  end if;
  return new;
end $$;
create trigger winner_identity before insert or update of employee_no,employee_name,status
  on award_cloud.records for each row execute function inventory.check_winner_identity();
create trigger pending_identity before insert or update of employee_no,employee_name
  on inventory.pending_prizes for each row execute function inventory.check_winner_identity();

-- One snapshot. Restrict inventory to public prize items. Include movements
-- after roster deletion, but never attribute shop reservations to an event.
create function inventory.reconcile(p_event bigint) returns jsonb
language sql stable security invoker set search_path=pg_catalog,pg_temp as $$
  with awards as (
    select r.*, l.id receipt from award_cloud.records r
    left join award_cloud.logs l on l.record_id=r.id where r.activity_id=p_event
  ), journal as (
    select m.*, i.name, rev.id reversal, rev.delta returned, rev.item_id returned_item,
      rev.activity_id returned_event, rev.record_id returned_record
    from inventory.movements m join inventory.items i on i.id=m.item_id and i.private_owner_id is null
    left join inventory.movements rev on rev.reverses=m.id
    where m.activity_id=p_event
  ), totals as (
    select prize_name name, sum(quantity) assigned,
      sum(quantity) filter(where status='CLAIMED') claimed,
      sum(quantity) filter(where status='WAITING') waiting
    from awards group by prize_name
  ), ledger as (
    select name, sum(reserved_delta) held,
      -sum(delta) filter(where kind in ('CLAIM','REVERSE')) issued
    from journal group by name
  ), stocks as (
    select * from award_cloud.stocks where activity_id=p_event
  ), lines as (
    select k.name,coalesce(t.assigned,0) assigned,coalesce(t.claimed,0) claimed,
      coalesce(t.waiting,0) waiting,coalesce(j.held,0) held,coalesce(j.issued,0) issued,
      coalesce(s.total_quantity,0) stock_total,coalesce(s.claimed_quantity,0) stock_claimed,
      coalesce(s.remaining_quantity,0) stock_waiting
    from (select name from totals union select name from ledger union select prize_name from stocks) k
    left join totals t using(name) left join ledger j using(name) left join stocks s on s.prize_name=k.name
  ), affected as (
    select distinct item_id from awards union select item_id from journal
  ), global_balance as (
    select i.name,i.reserved,i.shop_reserved,i.on_hand,
      coalesce(w.quantity,0) wanted,coalesce(q.quantity,0) approved,
      coalesce(m.units,0) units,coalesce(m.holds,0) holds
    from affected ids join inventory.items i on i.id=ids.item_id
    left join (
      select r.item_id,sum(r.quantity) quantity from award_cloud.records r
      join affected f using(item_id) join award_cloud.activities a on a.id=r.activity_id
      where r.status='WAITING' and a.status<>'ENDED' group by r.item_id
    ) w using(item_id)
    left join (
      select item_id,sum(quantity) quantity from inventory.shop_requests join affected using(item_id)
      where status='APPROVED' group by item_id
    ) q using(item_id)
    left join (
      select item_id,sum(delta) units,sum(reserved_delta) holds from inventory.movements join affected using(item_id)
      group by item_id
    ) m using(item_id)
    where i.private_owner_id is null
  ), problems as (
    select coalesce(a.id,m.record_id) record_id,a.employee_name,a.employee_no,a.prize_name,m.id movement_id,
      case when a.id is null then '出库缺少中奖记录'
        when a.status='CLAIMED' and a.receipt is null then '已领缺少签收记录'
        when a.status='WAITING' and a.receipt is not null then '待领仍有签收记录'
        when a.status='CLAIMED' and m.id is null then '缺少有效出库，核对历史导入'
        when a.status='WAITING' and m.id is not null then '待领仍有有效出库'
        when m.item_id<>a.item_id or -m.delta<>a.quantity then '出库物品或数量不符'
      end issue, m.name item
    from awards a full join (select * from journal where kind='CLAIM' and reversal is null) m
      on m.record_id=a.id
    union all
    select m.record_id,a.employee_name,a.employee_no,m.name,m.id,'冲正流水不匹配',m.name
    from journal m left join awards a on a.id=m.record_id
    where m.kind='CLAIM' and m.reversal is not null and
      (m.returned<>-m.delta or m.returned_item<>m.item_id or m.returned_event is distinct from p_event
        or m.returned_record is distinct from m.record_id)
    union all
    select c.record_id,c.employee_name,c.employee_no,c.prize_name,c.movement_id,'撤销缺少对应退库',c.prize_name
    from inventory.claim_adjustments c left join journal j on j.id=c.movement_id
    where c.activity_id=p_event and c.action='UNDO' and
      (j.kind is distinct from 'REVERSE' or j.delta<>c.quantity or j.record_id is distinct from c.record_id)
    union all
    select null,null,null,name,null,'共享库存总预留与活动、申领或流水不符',name
    from global_balance where reserved<>wanted+approved or shop_reserved<>approved or reserved<>holds
    union all
    select null,null,null,name,null,'共享实存与出入库流水不符',name
    from global_balance where on_hand<>units
  )
  select jsonb_build_object('asOf',statement_timestamp(),'status',ac.status,'name',ac.name,
    'roster',inventory.claim_register(p_event),'history',inventory.claim_history(p_event),
    'items',coalesce((select jsonb_agg(lines order by name) from lines),'[]'),
    'issues',coalesce((select jsonb_agg(problems order by record_id,movement_id) from problems where issue is not null),'[]'))
  from award_cloud.activities ac where ac.id=p_event
$$;

-- The existing Edge gateway ignores DELETE bodies. Accept a JSON POST and
-- call the original authenticated delete only after locking the exact version.
alter function award_cloud.prize_cloud_dispatch(text,text,jsonb,text,text) rename to dispatch_before_reconciliation;
create function award_cloud.prize_cloud_dispatch(p_method text,p_path text,p_body jsonb default '{}',p_session text default '',p_ip text default '')
returns jsonb language plpgsql security invoker set search_path=pg_catalog,pg_temp as $$
declare
  event_id bigint; row_id bigint; result jsonb; principal bigint; access_role text;
  checking boolean := p_method='GET' and p_path ~ '^/activities/[0-9]+/reconciliation$';
  preview boolean := p_method='POST' and p_path ~ '^/activities/[0-9]+/import-preview$';
  removing boolean := p_method='POST' and p_path ~ '^/activities/[0-9]+/(records|pending)/[0-9]+/remove$';
begin
  if p_method='POST' and p_path='/activities/package-import' then
    perform set_config('inventory.restoring_roster','yes',true);
    result:=award_cloud.dispatch_before_reconciliation(p_method,p_path,p_body,p_session,p_ip);
    perform set_config('inventory.restoring_roster','',true);
    return result;
  end if;
  if not (checking or preview or removing or (p_method='DELETE' and p_path ~ '^/activities/[0-9]+/(records|pending)/[0-9]+$')) then
    return award_cloud.dispatch_before_reconciliation(p_method,p_path,p_body,p_session,p_ip);
  end if;
  select u.id,u.role into principal,access_role from award_cloud.users u join award_cloud.sessions s on s.user_id=u.id
    where s.token_hash=encode(extensions.digest(p_session,'sha256'),'hex') and s.expires_at>now() and s.version=u.token_version;
  if not found then return jsonb_build_object('status',401,'body',jsonb_build_object('message','请重新登录')); end if;
  if access_role not in ('ADMIN','SUPER_ADMIN') then
    return jsonb_build_object('status',403,'body',jsonb_build_object('message','仅管理员可进行此操作')); end if;
  if p_method='DELETE' and p_path ~ '^/activities/[0-9]+/(records|pending)/[0-9]+$' then
    return jsonb_build_object('status',409,'body',jsonb_build_object('message','请刷新页面后核对版本再删除'));
  end if;
  event_id:=split_part(p_path,'/',3)::bigint;
  if preview then
    if not exists(select from award_cloud.activities where id=event_id) then raise exception '活动不存在'; end if;
    if jsonb_typeof(p_body->'rows') is distinct from 'array' or jsonb_array_length(p_body->'rows') not between 1 and 10000
      then raise exception '请导入 1 至 10000 条记录'; end if;
    return jsonb_build_object('status',200,'body',p_body->'rows');
  end if;
  if checking then
    result:=inventory.reconcile(event_id);
    if result is null then raise exception '活动不存在'; end if;
    return jsonb_build_object('status',200,'body',result);
  end if;
  perform id from award_cloud.activities where id=event_id for update;
  row_id:=split_part(p_path,'/',5)::bigint;
  if split_part(p_path,'/',4)='records' then
    perform id from award_cloud.records where activity_id=event_id and id=row_id and status='WAITING'
      and claim_revision::text=p_body->>'revision' for update;
  else
    -- Pending rows have no revision. Only the department can change in place.
    perform id from inventory.pending_prizes where activity_id=event_id and id=row_id
      and department=p_body->>'department' and employee_no=p_body->>'employee_no'
      and employee_name=p_body->>'employee_name' and prize_name=p_body->>'prize_name'
      and quantity::text=p_body->>'quantity' for update;
  end if;
  if not found then raise exception '名单已变动，请刷新后再删除'; end if;
  return award_cloud.dispatch_before_reconciliation('DELETE',left(p_path,-7),'{}',p_session,p_ip);
exception
  when raise_exception then return jsonb_build_object('status',409,'body',jsonb_build_object('message',sqlerrm));
  when numeric_value_out_of_range then return jsonb_build_object('status',400,'body',jsonb_build_object('message','编号无效'));
end $$;
revoke all on function inventory.check_winner_identity(),inventory.reconcile(bigint),
  award_cloud.prize_cloud_dispatch(text,text,jsonb,text,text) from public,anon,authenticated;
grant execute on function inventory.check_winner_identity(),inventory.reconcile(bigint),
  award_cloud.prize_cloud_dispatch(text,text,jsonb,text,text) to service_role;
