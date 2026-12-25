-- Only the privileged application dispatcher can invoke these routines.
-- The roster and the movement journal remain authoritative. No award is
-- claimed, unclaimed or re-reserved by this migration.
create table inventory.claim_adjustments (
  id bigint generated always as identity primary key,
  activity_id bigint not null,
  record_id bigint not null,
  employee_name text not null,
  employee_no text not null,
  department text not null,
  prize_name text not null,
  quantity integer not null check (quantity>0),
  action text not null check (action in ('CLAIM','UNDO')),
  activity_status text not null check (activity_status in ('ACTIVE','ENDED')),
  revision integer not null,
  actor_id bigint not null,
  actor text not null,
  reason text not null check (length(btrim(reason)) between 1 and 300),
  request_id uuid not null,
  movement_id bigint not null unique references inventory.movements(id),
  -- A copy of the original receipt survives even if a corrected row is later edited.
  receipt jsonb not null,
  created_at timestamptz not null default clock_timestamp(),
  unique (record_id,revision)
);
alter table inventory.claim_adjustments enable row level security;
revoke all on inventory.claim_adjustments from public,anon,authenticated,service_role;
grant select,insert on inventory.claim_adjustments to service_role;
grant usage on sequence inventory.claim_adjustments_id_seq to service_role;
create index claim_adjustments_by_event on inventory.claim_adjustments(activity_id,id desc);

-- A reversal releases a single issue, never the right to issue the same
-- revision twice. Existing issues stay untouched in revision bucket zero.
alter table inventory.movements add column claim_revision integer;
create unique index single_issue_per_revision on inventory.movements(record_id,coalesce(claim_revision,0))
  where kind='CLAIM';
drop index inventory.single_issue_per_record;

create function inventory.guard_claim_issue() returns trigger
language plpgsql set search_path=pg_catalog,pg_temp as $$
begin
  select r.claim_revision into new.claim_revision from award_cloud.records r
    where r.id=new.record_id and r.activity_id=new.activity_id and r.item_id=new.item_id
      and r.status='WAITING' and r.quantity=-new.delta for update;
  if not found or exists(select from inventory.movements m where m.record_id=new.record_id
      and m.kind='CLAIM' and not exists(select from inventory.movements rev where rev.reverses=m.id))
    then raise exception '奖品已出库或记录已变化，请刷新核对'; end if;
  return new;
end $$;
create trigger guard_claim_issue before insert on inventory.movements
  for each row when (new.kind='CLAIM') execute function inventory.guard_claim_issue();

-- Admin-only list. Never return the bearer token, even when listing an entire event.
create function inventory.claim_register(p_event bigint) returns jsonb
language sql stable set search_path=pg_catalog,pg_temp as $$
  select jsonb_build_object('records',coalesce(jsonb_agg(to_jsonb(entries) order by entries.id desc),'[]'),
    'pending',inventory.pending_list(p_event)) from (
    select r.id,r.activity_id,r.employee_name,r.employee_no,r.department,r.prize_name,r.quantity,
      r.claim_revision,r.status,r.claimed_time,i.unit,l.claim_type,l.actual_receiver,l.actual_receiver_no,
      l.claim_mode,l.claim_batch_id,l.staff_name,l.remark,b.pickup_department,
      (l.id is not null and m.id is not null) can_undo, (c.id is not null) manual_claim
    from award_cloud.records r join inventory.items i on i.id=r.item_id
    left join award_cloud.logs l on l.record_id=r.id
    left join award_cloud.batches b on b.id=l.claim_batch_id
    left join inventory.movements m on m.record_id=r.id and m.kind='CLAIM'
      and not exists(select from inventory.movements rev where rev.reverses=m.id)
    left join inventory.claim_adjustments c on c.movement_id=m.id and c.action='CLAIM'
    where r.activity_id=p_event
  ) entries
$$;

create function inventory.claim_history(p_event bigint) returns jsonb
language sql stable set search_path=pg_catalog,pg_temp as $$
  select coalesce(jsonb_agg(to_jsonb(rows) order by rows.id desc),'[]') from (
    select c.id,c.record_id,c.employee_name,c.employee_no,c.department,c.prize_name,c.quantity,
      c.action,c.actor,c.reason,c.movement_id,c.created_at,c.activity_status,
      c.receipt->>'actual_receiver' actual_receiver,c.receipt->>'actual_receiver_no' actual_receiver_no,
      c.receipt->>'staff_name' original_staff,c.receipt->>'created_time' original_time,
      c.receipt->>'claim_batch_id' original_batch,c.receipt->>'remark' original_remark
    from inventory.claim_adjustments c where c.activity_id=p_event
  ) rows
$$;

-- The unclaimed indicator is independent of claimed_count: a partially
-- served employee belongs to both sets. Pending allocations are separate.
create or replace function inventory.activity_list() returns jsonb
language sql stable set search_path=pg_catalog,inventory,pg_temp as $$
  with entries as (
    select activity_id,employee_no,status,quantity from award_cloud.records
    union all
    select activity_id,employee_no,'PENDING',quantity from inventory.pending_prizes
  ), people as (
    select activity_id,employee_no,sum(quantity) prize_total,
      coalesce(sum(quantity) filter(where status='PENDING'),0) pending,
      coalesce(sum(quantity) filter(where status='WAITING'),0) waiting,
      bool_or(status='CLAIMED') claimed from entries group by activity_id,employee_no
  ), totals as (
    select activity_id,count(*) winner_count,count(*) filter(where claimed) claimed_count,
      count(*) filter(where waiting>0) waiting_people,
      count(*) filter(where waiting>0 and claimed) partial_people,
      count(*) filter(where claimed and waiting=0 and pending=0) completed_people,
      sum(prize_total) prize_total,sum(waiting) waiting_quantity,sum(pending) pending_quantity
    from people group by activity_id
  )
  select coalesce(jsonb_agg(to_jsonb(a)||jsonb_build_object('winner_count',coalesce(t.winner_count,0),
    'claimed_count',coalesce(t.claimed_count,0),'completed_people',coalesce(t.completed_people,0),
    'waiting_people',coalesce(t.waiting_people,0),'partial_people',coalesce(t.partial_people,0),
    'waiting_quantity',coalesce(t.waiting_quantity,0),'prize_total',coalesce(t.prize_total,0),
    'pending_quantity',coalesce(t.pending_quantity,0)) order by a.id desc),'[]')
    from award_cloud.activities a left join totals t on t.activity_id=a.id
$$;

-- Lock in the same order as award_cloud.finish: activity, records, batches,
-- then stock in item order. An exception rolls back every selected line.
create function inventory.adjust_claim(principal bigint,p_event bigint,p jsonb) returns jsonb
language plpgsql set search_path=pg_catalog,pg_temp as $$
declare
  a award_cloud.activities; r award_cloud.records; first_row award_cloud.records; actor award_cloud.users;
  entry award_cloud.logs; original inventory.movements;
  operation text:=p->>'action'; reason_text text:=btrim(coalesce(p->>'reason',''));
  expected text; ids bigint[]; movement bigint; amount bigint:=0;
  who text; who_no text; via text:=coalesce(p->>'claimType','SELF');
begin
  select * into actor from award_cloud.users where id=principal and role in ('SUPER_ADMIN','ADMIN');
  if not found or current_setting('inventory.actor_id',true) is distinct from principal::text
    then raise exception '仅管理员可调整核销'; end if;
  if operation is null or operation not in ('CLAIM','UNDO') or jsonb_typeof(p->'reason') is distinct from 'string'
      or length(reason_text) not between 1 and 300 or reason_text !~ '[^[:space:]　]'
    then raise exception '请确认操作并填写原因，最多 300 字'; end if;
  if jsonb_typeof(p->'rows') is distinct from 'array' or jsonb_array_length(p->'rows') not between 1 and 1000
    or exists(select from jsonb_array_elements(p->'rows') x where coalesce(x->>'id','') !~ '^[1-9][0-9]{0,18}$'
      or coalesce(x->>'revision','') !~ '^[1-9][0-9]{0,9}$')
    then raise exception '请选择要调整的中奖记录并刷新版本'; end if;
  select array_agg((x->>'id')::bigint order by (x->>'id')::bigint) into ids from jsonb_array_elements(p->'rows') x;
  select * into a from award_cloud.activities where id=p_event for update;
  if not found or a.status not in ('ACTIVE','ENDED') or a.status is distinct from p->>'activityStatus'
    then raise exception '活动未开始或状态已变动，请刷新核对'; end if;
  expected:=case when operation='CLAIM' then 'WAITING' else 'CLAIMED' end;
  perform id from award_cloud.records where activity_id=a.id and id=any(ids) order by id for update;
  select * into first_row from award_cloud.records where id=ids[1] and activity_id=a.id;
  if not found or (select count(distinct rec.id) from jsonb_array_elements(p->'rows') x
      join award_cloud.records rec on rec.id=(x->>'id')::bigint and rec.claim_revision=(x->>'revision')::int
      where rec.activity_id=a.id and rec.status=expected and rec.employee_no=first_row.employee_no
        and rec.employee_name=first_row.employee_name)<>cardinality(ids)
    then raise exception '请只选择同一人的奖品。名单或核销状态已变化时，请刷新后重试'; end if;

  if operation='CLAIM' then
    if via='SELF' then
      who:=first_row.employee_name; who_no:=first_row.employee_no;
    elsif via='PROXY' then
      who:=btrim(p->>'actualReceiver'); who_no:=btrim(p->>'actualReceiverNo');
      if jsonb_typeof(p->'actualReceiver') is distinct from 'string' or jsonb_typeof(p->'actualReceiverNo') is distinct from 'string'
          or length(who) not between 1 and 100 or length(who_no) not between 1 and 80 or who_no=first_row.employee_no
        then raise exception '请核对代领人的姓名和工号'; end if;
      if a.allow_relaxed_proxy<>1 and not (
        a.allow_department_proxy and a.claim_mode='STAFF_VERIFY' and exists(
          select from inventory.department_members(a.id,who_no) m
            join inventory.department_members(a.id,first_row.employee_no) winner on winner.department=m.department
            where m.employee_name=who and winner.employee_name=first_row.employee_name and
              not exists(select from award_cloud.records x where x.id=any(ids) and btrim(x.department)<>m.department)
        )) then raise exception '本场不允许该代领方式，请核对代领人和部门'; end if;
    else raise exception '请核对领取方式'; end if;
  end if;

  -- Invalidate the old QR, including multi-person / cross-event receipts.
  -- No other record, log or inventory line in those batches is modified.
  perform b.id from award_cloud.batches b where not b.invalidated and exists(
    select from award_cloud.batch_items bi where bi.batch_id=b.id and bi.record_id=any(ids))
    order by b.id for update;
  update award_cloud.batches b set invalidated=true where not b.invalidated and exists(
    select from award_cloud.batch_items bi where bi.batch_id=b.id and bi.record_id=any(ids));

  for r in select * from award_cloud.records where id=any(ids) order by item_id,id loop
    amount:=amount+r.quantity;
    if operation='CLAIM' then
      -- Ended events have no holds. Re-reserve only this quantity and issue
      -- immediately, never consuming another event's or the shop's stock.
      if a.status='ENDED' then
        perform inventory.post(r.item_id,'RESERVE',0,r.quantity,'','结束后补核销预留',a.id,r.id);
      end if;
      update award_cloud.stocks set claimed_quantity=claimed_quantity+r.quantity,remaining_quantity=remaining_quantity-r.quantity
        where activity_id=a.id and prize_name=r.prize_name and remaining_quantity>=r.quantity;
      if not found then raise exception '活动待领数量不足，请刷新核对'; end if;
      movement:=inventory.post(r.item_id,'CLAIM',-r.quantity,-r.quantity,'活动发放','后台手动核销 · '||reason_text,a.id,r.id);
      insert into award_cloud.logs(record_id,staff_name,claim_type,actual_receiver,actual_receiver_no,remark,claim_mode)
        values(r.id,actor.display_name,via,who,who_no,'后台手动核销 · '||reason_text,'STAFF_VERIFY') returning * into entry;
    else
      select * into entry from award_cloud.logs where record_id=r.id for update;
      if not found then raise exception '缺少核销凭据，无法撤销'; end if;
      select m.* into original from inventory.movements m where m.record_id=r.id and m.kind='CLAIM'
        and not exists(select from inventory.movements rev where rev.reverses=m.id);
      if not found or original.item_id<>r.item_id or original.activity_id is distinct from a.id
          or original.delta<>-r.quantity or original.reserved_delta<>-r.quantity
        then raise exception '未找到对应的核销出库流水，历史导入记录请先核对库存'; end if;
      update award_cloud.stocks set claimed_quantity=claimed_quantity-r.quantity,remaining_quantity=remaining_quantity+r.quantity
        where activity_id=a.id and prize_name=r.prize_name and claimed_quantity>=r.quantity;
      if not found then raise exception '活动已领数量异常，请核对库存'; end if;
      movement:=inventory.post(r.item_id,'REVERSE',r.quantity,0,'撤销核销','后台撤销核销 · '||reason_text,a.id,r.id,original.id);
      if a.status='ACTIVE' then
        perform inventory.post(r.item_id,'RESERVE',0,r.quantity,'','撤销核销后恢复预留',a.id,r.id);
      end if;
    end if;

    insert into inventory.claim_adjustments(activity_id,record_id,employee_name,employee_no,department,prize_name,
        quantity,action,activity_status,revision,actor_id,actor,reason,request_id,movement_id,receipt)
      values(a.id,r.id,r.employee_name,r.employee_no,r.department,r.prize_name,r.quantity,operation,a.status,
        r.claim_revision,principal,actor.display_name,reason_text,(p->>'requestId')::uuid,movement,to_jsonb(entry));
    -- logs holds one current receipt per record. Archive first, in this transaction.
    if operation='UNDO' then delete from award_cloud.logs where id=entry.id; end if;
    update award_cloud.records set status=case when operation='CLAIM' then 'CLAIMED' else 'WAITING' end,
      claimed_time=case when operation='CLAIM' then entry.created_time end,
      claim_revision=claim_revision+1,claim_token=encode(extensions.gen_random_bytes(24),'hex') where id=r.id;
  end loop;
  return jsonb_build_object('action',operation,'count',cardinality(ids),'quantity',amount);
end $$;

revoke all on function inventory.guard_claim_issue(),inventory.claim_register(bigint),
  inventory.claim_history(bigint),inventory.adjust_claim(bigint,bigint,jsonb) from public,anon,authenticated;
grant execute on function inventory.guard_claim_issue(),inventory.claim_register(bigint),
  inventory.claim_history(bigint),inventory.adjust_claim(bigint,bigint,jsonb) to service_role;

-- Patch only the existing authenticated routes and request-id transaction.
-- Fail closed if an operator deploys this over a different implementation.
do $migration$
declare
  source text; before_text text; after_text text; digest text;
begin
  select replace(pg_get_functiondef(oid),chr(13),''),md5(replace(prosrc,chr(13),''))
    into source,digest from pg_proc where oid='inventory.change(bigint,text,jsonb)'::regprocedure;
  before_text:=$old$  if p_path='/inventory/items' then answer:=inventory.put_item(p_body);$old$;
  after_text:=$new$  if p_path ~ '^/activities/[0-9]+/claim-adjustments$' then
    answer:=inventory.adjust_claim(principal,split_part(p_path,'/',3)::bigint,p_body);
  elsif p_path='/inventory/items' then answer:=inventory.put_item(p_body);$new$;
  if digest is distinct from 'ec6b947ca1e5b851aa76b660591ec93d' or strpos(source,before_text)=0
    then raise exception 'Unexpected inventory.change baseline'; end if;
  execute replace(source,before_text,after_text);

  select replace(pg_get_functiondef(oid),chr(13),''),md5(replace(prosrc,chr(13),''))
    into source,digest from pg_proc where oid='award_cloud.prize_cloud_dispatch(text,text,jsonb,text,text)'::regprocedure;
  before_text:=$old$    elsif p_method='GET' and p_path ~ '^/activities/[0-9]+/roster$' then$old$;
  after_text:=$new$    elsif (p_method='GET' and p_path ~ '^/activities/[0-9]+/(claim-register|claim-adjustments)$')
        or (p_method='POST' and p_path ~ '^/activities/[0-9]+/claim-adjustments$') then
      if u.role is null or u.role not in ('ADMIN','SUPER_ADMIN') then
        return jsonb_build_object('status',403,'body',jsonb_build_object('message','仅管理员可查看或调整核销')); end if;
      event_id:=split_part(p_path,'/',3)::bigint;
      if not exists(select from award_cloud.activities where id=event_id) then raise exception '活动不存在'; end if;
      if p_method='POST' then answer:=inventory.change(u.id,p_path,p_body);
      elsif p_path like '%/claim-register' then answer:=inventory.claim_register(event_id);
      else answer:=inventory.claim_history(event_id);
      end if;
$new$||before_text;
  if digest is distinct from '6285087251341cfe3c44b89d83c7fd4a' or strpos(source,before_text)=0
    then raise exception 'Unexpected award_cloud.prize_cloud_dispatch baseline'; end if;
  source:=replace(source,before_text,after_text);
  source:=replace(source,$old$'pending_quantity',x->'pending_quantity'$old$,
    $new$'waiting_people',x->'waiting_people','partial_people',x->'partial_people',
          'waiting_quantity',x->'waiting_quantity','completed_people',x->'completed_people',
          'pending_quantity',x->'pending_quantity'$new$);
  execute replace(source,'3.4.0-inventory','3.6.0-inventory');

  select replace(pg_get_functiondef(oid),chr(13),''),md5(replace(prosrc,chr(13),''))
    into source,digest from pg_proc where oid='inventory.overview()'::regprocedure;
  before_text:=$old$    'waiting',(select count(*)$old$;
  after_text:=$new$    'waiting_people',(select count(distinct r.employee_no) from award_cloud.records r
       join award_cloud.activities a on a.id=r.activity_id where r.status='WAITING' and a.status<>'ENDED'),
    'waiting_quantity',(select coalesce(sum(r.quantity),0) from award_cloud.records r
       join award_cloud.activities a on a.id=r.activity_id where r.status='WAITING' and a.status<>'ENDED'),
$new$||before_text;
  if digest is distinct from '417a34bc982fe8167466e9ef7b5355be' or strpos(source,before_text)=0
    then raise exception 'Unexpected inventory.overview baseline'; end if;
  execute replace(source,before_text,after_text);

  -- The JD wrapper serves health checks before dispatching the other routes.
  select replace(pg_get_functiondef(oid),chr(13),''),md5(replace(prosrc,chr(13),''))
    into source,digest from pg_proc where oid='public.prize_cloud_api(text,text,jsonb,text,text)'::regprocedure;
  if digest is distinct from '31f377bb16248f12503cbc5211ff0bca' or strpos(source,'3.5.0-inventory')=0
    then raise exception 'Unexpected prize_cloud_api baseline'; end if;
  execute replace(source,'3.5.0-inventory','3.6.0-inventory');
end $migration$;
