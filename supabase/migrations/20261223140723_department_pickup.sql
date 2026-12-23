-- Scoped pickup never grants open-ended proxy rights. No roster or stock is
-- rewritten on installation. Existing activities keep their mode and status.
set local lock_timeout='5s';
alter table award_cloud.activities add column allow_department_proxy boolean not null default true;
alter table award_cloud.batches add column pickup_department text
  check (pickup_department is null or (activity_id is not null and claim_mode='STAFF_VERIFY'
    and length(btrim(pickup_department)) between 1 and 120));
grant update(department) on inventory.pending_prizes to service_role;
create index records_department_waiting on award_cloud.records(activity_id,department,employee_no) where status='WAITING';
create index records_person_events on award_cloud.records(employee_no,activity_id);
create index pending_person_events on inventory.pending_prizes(employee_no,activity_id);

-- A pending prize can establish the receiver's identity but never appears in
-- the public prize list. Ambiguous names or departments fail closed.
create function inventory.department_members(p_event bigint,p_no text default null)
returns table(activity_id bigint,employee_no text,employee_name text,department text)
language sql stable security invoker set search_path=pg_catalog,pg_temp as $$
  with people as (
    select r.activity_id,r.employee_no,r.employee_name,btrim(r.department) department
    from award_cloud.records r where (p_event is null or r.activity_id=p_event) and (p_no is null or r.employee_no=p_no)
    union all
    select p.activity_id,p.employee_no,p.employee_name,btrim(p.department)
    from inventory.pending_prizes p where (p_event is null or p.activity_id=p_event) and (p_no is null or p.employee_no=p_no)
  )
  select p.activity_id,p.employee_no,min(p.employee_name),max(p.department) from people p
    group by p.activity_id,p.employee_no
    having count(distinct p.employee_name)=1 and count(distinct nullif(p.department,''))=1
      and length(max(p.department)) between 1 and 120
      and max(p.department) not in ('—','-','待确认','待核实','待核对','未知','未匹配','未填写','未分配','待补充')
$$;

-- Only the validated receiver's own choice is returned, never a searchable
-- list of other departments. The global entry point still picks one activity.
create function inventory.pickup_options(p jsonb,p_global boolean)
returns jsonb language sql stable security invoker set search_path=pg_catalog,pg_temp as $$
  select coalesce(jsonb_agg(jsonb_build_object('activityToken',a.public_token,'activityName',a.name,
    'department',m.department) order by a.id desc),'[]')
    from inventory.department_members(null,coalesce(btrim(p->>'employeeNo'),'')) m
    join award_cloud.activities a on a.id=m.activity_id
    where m.employee_name=btrim(p->>'employeeName') and (p_global or a.public_token=p->>'activityToken')
      and a.status='ACTIVE' and a.claim_mode='STAFF_VERIFY' and a.allow_department_proxy
$$;

create function inventory.mask_employee_no(p_no text) returns text
language sql immutable strict security invoker set search_path=pg_catalog,pg_temp as $$
  select '••••' || case when length(p_no)>3 then right(p_no,2) else '' end
$$;

create function inventory.pickup_lines(p_event bigint,p_department text)
returns table(id bigint,claim_revision integer,employee_no text,employee_name text,prize_name text,quantity integer,unit text)
language sql stable security invoker set search_path=pg_catalog,pg_temp as $$
  select r.id,r.claim_revision,r.employee_no,r.employee_name,r.prize_name,r.quantity,i.unit
    from award_cloud.records r join inventory.items i on i.id=r.item_id
    join inventory.department_members(p_event) m on m.employee_no=r.employee_no and m.department=p_department
    where r.activity_id=p_event and r.status='WAITING' and btrim(r.department)=p_department
$$;

create function inventory.check_pickup(p_event bigint,p_name text,p_no text,p_department text,p_ids bigint[] default null)
returns void language plpgsql security invoker set search_path=pg_catalog,pg_temp as $$
begin
  if not exists(select from award_cloud.activities a join inventory.department_members(p_event,p_no) m
       on m.activity_id=a.id where a.id=p_event and a.status='ACTIVE' and a.claim_mode='STAFF_VERIFY'
       and a.allow_department_proxy and m.employee_name=p_name and m.employee_no=p_no and m.department=p_department)
    then raise exception '本场活动暂不能为该部门代领，请核对本人姓名、工号和部门后重试'; end if;
  if p_ids is not null and (cardinality(p_ids) not between 1 and 1000 or
     (select count(*) from inventory.pickup_lines(p_event,p_department) l where l.id=any(p_ids))<>cardinality(p_ids))
    then raise exception '待领清单已变化，请重新选择本部门奖品'; end if;
end $$;

create function inventory.department_pickup(p jsonb,issue boolean)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,pg_temp as $$
declare
  v_event bigint; v_name text:=btrim(p->>'receiverName'); v_no text:=btrim(p->>'receiverEmployeeNo');
  v_department text:=btrim(p->>'department'); selected bigint[]; result jsonb; b award_cloud.batches;
begin
  if coalesce(length(v_name),0) not between 1 and 100 or coalesce(length(v_no),0) not between 1 and 80
    or coalesce(length(v_department),0) not between 1 and 120 or jsonb_typeof(p->'receiverEmployeeNo') is distinct from 'string'
    or jsonb_typeof(p->'receiverName') is distinct from 'string' or jsonb_typeof(p->'department') is distinct from 'string'
    then raise exception '请先核对姓名、工号并选择部门'; end if;
  -- Serialize against edits, allocation and verification; do not trust any
  -- department, ticket, price, quantity or other person supplied by the UI.
  select a.id into v_event from award_cloud.activities a where a.public_token=p->>'activityToken' for share;
  if not found then raise exception '活动不存在'; end if;
  if issue then
    if jsonb_typeof(p->'recordIds') is distinct from 'array' or jsonb_array_length(p->'recordIds') not between 1 and 1000
      or jsonb_typeof(p->'recordRevisions') is distinct from 'object'
      or exists(select from jsonb_array_elements_text(p->'recordIds') x where coalesce(x,'') !~ '^[1-9][0-9]{0,18}$')
      then raise exception '请选择 1 至 1000 条待领取记录'; end if;
    select array_agg(x::bigint order by x::bigint) into selected from jsonb_array_elements_text(p->'recordIds') x;
  end if;
  perform inventory.check_pickup(v_event,v_name,v_no,v_department,selected);
  if not issue then
    select coalesce(jsonb_agg(jsonb_build_object('key',x.person_key,'name',x.employee_name,
      'numberHint',inventory.mask_employee_no(x.employee_no),'isSelf',x.employee_no=v_no,'records',x.lines)
      order by (x.employee_no=v_no) desc,x.employee_name,x.person_key),'[]') into result
    from (select min(l.id) person_key,l.employee_no,l.employee_name,
      jsonb_agg(jsonb_build_object('id',l.id,'claim_revision',l.claim_revision,'prize_name',l.prize_name,
        'quantity',l.quantity,'unit',l.unit) order by l.id) lines
      from inventory.pickup_lines(v_event,v_department) l group by l.employee_no,l.employee_name) x;
    return jsonb_build_object('people',result);
  end if;
  if exists(select from award_cloud.records r where r.id=any(selected) and
      (p->'recordRevisions'->>(r.id::text)) is distinct from r.claim_revision::text)
    then raise exception '奖品或数量已变更，请重新选择'; end if;
  insert into award_cloud.batches(activity_id,receiver_name,receiver_employee_no,claim_mode,pickup_department)
    values(v_event,v_name,v_no,'STAFF_VERIFY',v_department) returning * into b;
  insert into award_cloud.batch_items(batch_id,record_id) select b.id,unnest(selected);
  return jsonb_build_object('batchToken',b.batch_token,'claimMode',b.claim_mode);
end $$;

-- Department-only edits apply to this activity and exact employee, never
-- overwrite a claim receipt, and do not book another inventory movement.
create function inventory.set_departments(p_event bigint,p_rows jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,pg_temp as $$
declare
  state text; changed bigint[]; n integer; people_count integer;
begin
  select status into state from award_cloud.activities where id=p_event for update;
  if not found or state='ENDED' then raise exception '活动不存在或已结束'; end if;
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows) not between 1 and 10000
    or exists(select from jsonb_array_elements(p_rows) v where
      jsonb_typeof(v->'employeeName') is distinct from 'string' or jsonb_typeof(v->'employeeNo') is distinct from 'string'
      or jsonb_typeof(v->'department') is distinct from 'string'
      or length(btrim(v->>'employeeName')) not between 1 and 100 or length(btrim(v->>'employeeNo')) not between 1 and 80
      or length(btrim(v->>'department')) not between 1 and 120 or (v->>'department') ~ '[[:cntrl:]]'
      or jsonb_typeof(v->'previous') is distinct from 'array')
    then raise exception '请核对部门表中的姓名、工号、部门和原名单'; end if;
  people_count:=jsonb_array_length(p_rows);
  if (select count(distinct btrim(x->>'employeeNo')) from jsonb_array_elements(p_rows) x)<>people_count
    then raise exception '部门表有重复工号，请先合并'; end if;
  -- Compare both the previous departments and exact row/revision set that the
  -- administrator previewed. A concurrent edit needs a fresh preview.
  if exists(
    with wanted as (
      select btrim(x->>'employeeNo') emp,btrim(x->>'employeeName') person,btrim(x->>'department') target,x->'previous' prev
        from jsonb_array_elements(p_rows) x
    ), roster as (
      select r.employee_no emp,r.employee_name person,r.department dept,r.status='CLAIMED' claimed,
        jsonb_build_object('id',r.id,'revision',r.claim_revision,'department',r.department,'status',r.status) line
        from award_cloud.records r where r.activity_id=p_event
      union all
      select p.employee_no,p.employee_name,p.department,false,
        jsonb_build_object('id',p.id,'revision',0,'department',p.department,'status','PENDING')
        from inventory.pending_prizes p where p.activity_id=p_event
    ), current_list as (
      select emp,min(person) as person,count(distinct person) names,jsonb_agg(line) snapshot,
        bool_or(not claimed) editable,max(nullif(btrim(dept),'')) filter(where claimed) claimed_max,
        min(nullif(btrim(dept),'')) filter(where claimed) claimed_min from roster group by emp
    )
    select from wanted w left join current_list c using(emp) where c.emp is null or c.names<>1 or c.person<>w.person
      or not c.editable or not (w.prev @> c.snapshot and c.snapshot @> w.prev)
      or c.claimed_max<>w.target or c.claimed_min<>w.target
  ) then raise exception '姓名、工号或部门与当前名单不符，或记录已领取，请刷新后重新核对'; end if;
  with changes as (
    update award_cloud.records r set department=btrim(x->>'department'),claim_revision=r.claim_revision+1,
      claim_token=encode(extensions.gen_random_bytes(24),'hex')
    from jsonb_array_elements(p_rows) x where r.activity_id=p_event and r.employee_no=btrim(x->>'employeeNo')
      and r.status='WAITING' and r.department<>btrim(x->>'department') returning r.id
  ) select coalesce(array_agg(id),'{}') into changed from changes;
  update inventory.pending_prizes p set department=btrim(x->>'department')
    from jsonb_array_elements(p_rows) x where p.activity_id=p_event and p.employee_no=btrim(x->>'employeeNo')
      and p.department<>btrim(x->>'department');
  get diagnostics n=row_count;
  update award_cloud.batches b set invalidated=true where b.status='WAITING' and not b.invalidated and (
    exists(select from award_cloud.batch_items bi where bi.batch_id=b.id and bi.record_id=any(changed))
    or (b.activity_id=p_event and b.pickup_department is not null and exists(
      select from jsonb_array_elements(p_rows) x where b.receiver_employee_no=btrim(x->>'employeeNo')
        and b.pickup_department<>btrim(x->>'department'))));
  return jsonb_build_object('people',people_count,'records',cardinality(changed),'pending',n);
end $$;

-- Reject an obsolete departmental ticket permanently after the event closes
-- or switches mode, even if it is reopened later.
create function inventory.close_pickups()
returns trigger language plpgsql security invoker set search_path=pg_catalog,pg_temp as $$
begin
  if not new.allow_department_proxy or new.status<>'ACTIVE' or new.claim_mode<>'STAFF_VERIFY' then
    update award_cloud.batches set invalidated=true where activity_id=new.id and pickup_department is not null
      and status='WAITING' and not invalidated;
  end if;
  return new;
end $$;
create trigger close_pickups after update of status,claim_mode,allow_department_proxy on award_cloud.activities
  for each row execute function inventory.close_pickups();

revoke all on function inventory.department_members(bigint,text),inventory.pickup_options(jsonb,boolean),
  inventory.mask_employee_no(text),inventory.pickup_lines(bigint,text),inventory.check_pickup(bigint,text,text,text,bigint[]),
  inventory.department_pickup(jsonb,boolean),inventory.set_departments(bigint,jsonb),inventory.close_pickups()
  from public,anon,authenticated;
grant execute on function inventory.department_members(bigint,text),inventory.pickup_options(jsonb,boolean),
  inventory.mask_employee_no(text),inventory.pickup_lines(bigint,text),inventory.check_pickup(bigint,text,text,text,bigint[]),
  inventory.department_pickup(jsonb,boolean),inventory.set_departments(bigint,jsonb),inventory.close_pickups()
  to service_role;

create or replace function inventory.import_event(pack jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,award_cloud,pg_temp
set timezone='Asia/Shanghai' as $$
declare
  a award_cloud.activities; event jsonb:=pack->'activity'; r award_cloud.records;
  rowdata jsonb; logdata jsonb; batch_data jsonb; new_batch bigint; batch_map jsonb:='{}';
begin
  if coalesce(pack->>'format','') not in ('enterprise-gift-package','cloud-giftpkg-v2','cloud-giftpkg-v3')
    or jsonb_typeof(pack->'records') is distinct from 'array' or jsonb_array_length(pack->'records')>10000
    or coalesce(btrim(event->>'name'),'')='' then raise exception '活动包格式或版本不支持'; end if;
  perform pg_advisory_xact_lock(27312,hashtext(btrim(event->>'name')));
  if exists(select from award_cloud.activities where name=btrim(event->>'name')) then
    raise exception '同名活动已存在，未重复导入。请先核对活动';
  end if;
  insert into award_cloud.activities(name,description,start_time,end_time,status,claim_mode,allow_relaxed_proxy)
    values(btrim(event->>'name'),coalesce(event->>'description',''),nullif(event->>'start_time',''),nullif(event->>'end_time',''),
    coalesce(event->>'status','NOT_STARTED'),coalesce(event->>'claim_mode','STAFF_VERIFY'),
    case when event->>'allow_relaxed_proxy' in ('true','1') then 1 else 0 end) returning * into a;
  if event ? 'allow_department_proxy' then
    update award_cloud.activities set allow_department_proxy=(event->>'allow_department_proxy')::boolean
      where id=a.id returning * into a;
  end if;
  for batch_data in select value from jsonb_array_elements(coalesce(pack->'batches','[]')) loop
    if batch_data->>'status'='COMPLETED' then
      insert into award_cloud.batches(activity_id,receiver_name,receiver_employee_no,claim_mode,status,created_at,completed_at,pickup_department)
        values(a.id,batch_data->>'receiver_name',batch_data->>'receiver_employee_no',batch_data->>'claim_mode',
        'COMPLETED',(batch_data->>'created_at')::timestamptz,(batch_data->>'completed_at')::timestamptz,nullif(batch_data->>'pickup_department','')) returning id into new_batch;
      batch_map:=batch_map||jsonb_build_object(batch_data->>'id',new_batch);
    end if;
  end loop;
  for rowdata in select value from jsonb_array_elements(pack->'records') loop
    if coalesce(btrim(rowdata->>'employee_name'),'')='' or coalesce(btrim(rowdata->>'employee_no'),'')='' then
      raise exception '活动包中姓名、工号不可为空'; end if;
    insert into award_cloud.records(activity_id,employee_name,employee_no,department,prize_name,quantity,status,claimed_time)
      values(a.id,btrim(rowdata->>'employee_name'),btrim(rowdata->>'employee_no'),coalesce(rowdata->>'department',''),
        rowdata->>'prize_name',inventory.whole(rowdata->>'quantity',1),coalesce(rowdata->>'status','WAITING'),
        case when rowdata->>'status'='CLAIMED' then (rowdata->>'claimed_time')::timestamptz end) returning * into r;
    if r.status='CLAIMED' then
      logdata:=rowdata;
      if rowdata->>'staff_name' is null then
        select value into logdata from jsonb_array_elements(coalesce(pack->'logs','[]')) where value->>'record_id'=rowdata->>'id' limit 1;
      end if;
      new_batch:=(batch_map->>(logdata->>'claim_batch_id'))::bigint;
      if new_batch is not null then insert into award_cloud.batch_items values(new_batch,r.id); end if;
      insert into award_cloud.logs(record_id,staff_name,claim_type,actual_receiver,actual_receiver_no,remark,created_time,claim_batch_id,claim_mode)
        values(r.id,coalesce(logdata->>'staff_name','历史导入'),coalesce(logdata->>'claim_type','SELF'),
          coalesce(nullif(logdata->>'actual_receiver',''),r.employee_name),coalesce(nullif(logdata->>'actual_receiver_no',''),r.employee_no),
          left('历史导入 · '||coalesce(logdata->>'remark',''),500),coalesce((logdata->>'created_time')::timestamptz,r.claimed_time,now()),
          new_batch,coalesce(logdata->>'claim_mode',a.claim_mode));
    end if;
  end loop;
  perform inventory.sync_event(a.id,a.status,a.status);
  return to_jsonb(a);
end $$;
-- Single claim, batch, cross-event and self-sign all come through this function.
create or replace function award_cloud.finish(p_ids bigint[],p_name text,p_no text,p_staff text,p_remark text,
  p_batch bigint default null,p_self boolean default false)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,award_cloud,pg_temp as $$
declare
  line record; n integer; amount bigint; batch_row award_cloud.batches;
begin
  if coalesce(cardinality(p_ids),0) not between 1 and 1000 then raise exception '领取清单必须为 1 到 1000 条'; end if;
  perform a.id from award_cloud.activities a where a.id in
    (select activity_id from award_cloud.records where id=any(p_ids)) order by a.id for update;
  perform r.id from award_cloud.records r where r.id=any(p_ids) order by r.id for update;
  if p_batch is not null then
    select * into batch_row from award_cloud.batches where id=p_batch for update;
    if not found or batch_row.invalidated then raise exception '名单有变更，请重新生成领取凭证'; end if;
    if batch_row.status<>'WAITING' then raise exception '该批次已核销，请勿重复操作'; end if;
    if batch_row.activity_id is not null and exists(select from award_cloud.activities
      where id=batch_row.activity_id and claim_mode<>batch_row.claim_mode) then
      raise exception '活动领取方式已变更，请重新生成领取凭证'; end if;
  end if;
  select count(*),sum(quantity) into n,amount from award_cloud.records where id=any(p_ids) and status='WAITING';
  if n<>cardinality(p_ids) then raise exception '部分奖品不存在或已领取，整批已取消'; end if;
  if exists(select from award_cloud.records r join award_cloud.activities a on a.id=r.activity_id
    where r.id=any(p_ids) and (a.status<>'ACTIVE' or (p_self and a.claim_mode<>'SELF_CLAIM')
      or (p_batch is null and a.claim_mode<>'STAFF_VERIFY'))) then
    raise exception '活动未开放或需要工作人员核销';
  end if;
  if batch_row.pickup_department is not null then
    if p_self or batch_row.receiver_name<>p_name or batch_row.receiver_employee_no<>p_no then
      raise exception '部门代领需要工作人员核销'; end if;
    perform inventory.check_pickup(batch_row.activity_id,p_name,p_no,batch_row.pickup_department,p_ids);
  elsif p_batch is not null and exists(select from award_cloud.records r join award_cloud.activities a on a.id=r.activity_id
    where r.id=any(p_ids) and (r.employee_name<>p_name or r.employee_no<>p_no) and a.allow_relaxed_proxy<>1) then
    raise exception '部分活动已关闭代领';
  end if;
  if p_self then
    perform set_config('inventory.actor_id','',true);
    perform set_config('inventory.actor','员工自领取',true);
  end if;
  if coalesce(btrim(p_name),'')='' or coalesce(btrim(p_no),'')='' or length(p_name)>100 or length(p_no)>80 or length(p_remark)>500 then
    raise exception '请核对领取人信息和备注长度'; end if;
  for line in select * from award_cloud.records where id=any(p_ids) order by item_id,id loop
    update award_cloud.stocks set claimed_quantity=claimed_quantity+line.quantity,remaining_quantity=remaining_quantity-line.quantity
      where activity_id=line.activity_id and prize_name=line.prize_name and remaining_quantity>=line.quantity;
    if not found then raise exception '活动预留不足，整批领取已取消'; end if;
    perform inventory.post(line.item_id,'CLAIM',-line.quantity,-line.quantity,'活动发放',
      case when p_batch is null then '单笔核销' else '领取批次 #'||p_batch end,line.activity_id,line.id);
  end loop;
  insert into award_cloud.logs(record_id,staff_name,claim_type,actual_receiver,actual_receiver_no,remark,
      claim_batch_id,global_claim_batch_id,claim_mode)
    select r.id,p_staff,case when r.employee_name=p_name and r.employee_no=p_no then 'SELF' else 'PROXY' end,
      p_name,p_no,coalesce(p_remark,''),p_batch,case when batch_row.activity_id is null then p_batch end,
      case when p_self then 'SELF_CLAIM' else 'STAFF_VERIFY' end
    from award_cloud.records r where r.id=any(p_ids);
  update award_cloud.records set status='CLAIMED',claimed_time=now() where id=any(p_ids);
  if p_batch is not null then update award_cloud.batches set status='COMPLETED',completed_at=now() where id=p_batch; end if;
  return jsonb_build_object('count',n,'quantity',amount,'completedAt',now());
end $$;

create or replace function inventory.ticket(p_path text,p_method text,p jsonb,staff text)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,award_cloud,pg_temp as $$
declare
  is_public boolean:=p_path like '/public/%';
  is_batch boolean:=p_path like '/claim-batches/%' or p_path like '/public/batches/%';
  token_value text:=split_part(p_path,'/',case when is_public then 4 else 3 end);
  b award_cloud.batches; r award_cloud.records; ids bigint[]; response jsonb; receiver text; emp_no text;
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
      'is_global',case when b.activity_id is null then 1 else 0 end);
  end if;
  select * into r from award_cloud.records where claim_token=token_value;
  if not found then raise exception '领取凭证无效或已更新'; end if;
  if p_method='POST' and not is_public then
    perform id from award_cloud.activities where id=r.activity_id for update;
    select * into r from award_cloud.records where claim_token=token_value for update;
    if not found then raise exception '名单有变更，请重新查询'; end if;
    receiver:=r.employee_name; emp_no:=r.employee_no;
    if p->>'claimType'='PROXY' then
      receiver:=btrim(p->>'actualReceiver'); emp_no:=btrim(p->>'actualReceiverNo');
    end if;
    perform award_cloud.finish(array[r.id],receiver,emp_no,staff,coalesce(p->>'remark',''));
  end if;
  select jsonb_build_object('id',rec.id,'employee_name',rec.employee_name,'employee_no',rec.employee_no,
    'activity_name',a.name,'activity_status',a.status,'claim_mode',a.claim_mode,'prize_name',rec.prize_name,'quantity',rec.quantity,'unit',i.unit,
    'status',rec.status,'claim_token',rec.claim_token,'claimed_time',rec.claimed_time)
    ||case when is_public then '{}'::jsonb else jsonb_build_object('department',rec.department,
       'staff_name',l.staff_name,'created_time',l.created_time,'claim_type',l.claim_type) end into response
  from award_cloud.records rec join award_cloud.activities a on a.id=rec.activity_id
  join inventory.items i on i.id=rec.item_id left join award_cloud.logs l on l.record_id=rec.id where rec.claim_token=token_value;
  if response is null then raise exception '领取凭证已更新'; end if;
  return response;
end $$;

create or replace function award_cloud.prize_cloud_dispatch(p_method text,p_path text,p_body jsonb default '{}',p_session text default '',p_ip text default '')
returns jsonb language plpgsql security invoker set search_path=pg_catalog,award_cloud,extensions,pg_temp as $$
declare
  u award_cloud.users; answer jsonb; event_id bigint; a award_cloud.activities;
  is_ticket boolean; is_public boolean; response jsonb;
begin
  if p_path='/health' and p_method='GET' then
    return jsonb_build_object('status',200,'body',jsonb_build_object('ok',true,'version','3.2.0-inventory'));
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
