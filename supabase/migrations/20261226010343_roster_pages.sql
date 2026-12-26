-- Read-only activity roster. Restrict by event before grouping or searching.
set local lock_timeout='5s';
create index roster_event_status_id on award_cloud.records(activity_id,status,id desc);
create index pending_event_id on inventory.pending_prizes(activity_id,id);
create index roster_change_event_id on inventory.claim_adjustments(activity_id,id desc);

-- Only project fields used by the admin views. No tokens or raw receipts.
create view inventory.roster_rows with (security_invoker=true) as
  select activity_id,id,employee_no,employee_name,department,prize_name,quantity,
    status,claim_revision,claimed_time from award_cloud.records
  union all
  select activity_id,id,employee_no,employee_name,department,prize_name,quantity,
    'PENDING',0,null from inventory.pending_prizes;
revoke all on inventory.roster_rows from public,anon,authenticated;
grant select on inventory.roster_rows to service_role;

create function inventory.roster_page(ev bigint,params jsonb,exporting boolean) returns jsonb
language plpgsql stable security invoker set search_path=pg_catalog,pg_temp as $$
declare
  tab text:=coalesce(params->>'view','winners');
  query_text text:=lower(btrim(coalesce(params->>'keyword','')));
  dept text:=coalesce(params->>'department','');
  which text:=coalesce(params->>'status','');
  missing boolean:=coalesce(params->>'missingOnly','false')='true';
  per_page integer:=coalesce((params->>'size')::integer,30);
  requested integer:=coalesce((params->>'page')::integer,1);
  answer jsonb;
begin
  if tab not in ('winners','issued','waiting','history') or per_page not between 1 and 100
    or requested<1 or length(query_text)>300 then raise exception '请核对名单查询参数'; end if;
  if not exists(select from award_cloud.activities where id=ev) then raise exception '活动不存在'; end if;

  with roster as materialized (
    select r.*,coalesce(btrim(department),'') in ('','—','-','待确认','待核实','待核对','未知','未匹配','未填写','未分配','待补充') blank
    from inventory.roster_rows r where activity_id=ev
  ), people as materialized (
    select employee_no,min(employee_name)<>max(employee_name) conflict,
      bool_or(status='CLAIMED') taken,bool_or(status='WAITING') waiting,
      bool_or(status='PENDING') pending,bool_or(status<>'CLAIMED' and blank) incomplete,
      min(department) filter(where not blank)<>max(department) filter(where not blank) mixed
    from roster group by employee_no
  ), summary as (
    select count(*) people,count(*) filter(where conflict) conflicts,
      count(*) filter(where waiting) waiting_people,
      count(*) filter(where waiting and taken and not conflict) partial,
      count(*) filter(where waiting and not taken and not conflict) untouched,
      count(*) filter(where taken and not waiting and not pending and not conflict) completed,
      count(*) filter(where incomplete) missing_people,
      count(*) filter(where mixed) mixed_dept
    from people
  ), alerts as (
    select count(*) n from (
      select employee_name from roster where tab='winners'
      group by employee_name having min(employee_no)<>max(employee_no)
    ) duplicates join (select distinct employee_name,employee_no from roster where tab='winners') identities using(employee_name)
  ), quantities as (
    select coalesce(sum(quantity),0) total,coalesce(sum(quantity) filter(where status='WAITING'),0) waiting,
      coalesce(sum(quantity) filter(where status='CLAIMED'),0) claimed,
      coalesce(sum(quantity) filter(where status='PENDING'),0) pending from roster
  ), changes as (
    select c.id,c.employee_no,c.employee_name,c.department,c.prize_name,c.quantity,c.action,c.actor,c.reason,
      c.receipt->>'actual_receiver' receiver,c.receipt->>'actual_receiver_no' receiver_no,
      c.receipt->>'staff_name' staff,c.movement_id
    from inventory.claim_adjustments c where tab='history' and c.activity_id=ev
  ), candidates as materialized (
    -- Formal rows newest first, then staged rows in import order. The two
    -- tables have independent ids, so use the source as a separate sort key.
    select r.employee_no,r.id,r.status='PENDING' staged,r.quantity::bigint units,
      null::text sort_dept,null::text sort_name
    from roster r
    left join award_cloud.logs l on query_text<>'' and r.status='CLAIMED' and l.record_id=r.id
    where tab in ('winners','issued') and (tab='winners' or r.status='CLAIMED')
      and (not (params ? 'employeeNo') or r.employee_no=params->>'employeeNo')
      and (not (params ? 'pendingPrize') or (r.status='PENDING' and r.prize_name=params->>'pendingPrize'))
      and (not missing or (r.blank and r.status<>'CLAIMED')) and (dept='' or r.department=dept)
      and (which='' or case when tab='winners' then r.status=which
        when which='MANUAL' then exists(
          select from inventory.claim_adjustments c join inventory.movements m on m.id=c.movement_id
          where c.record_id=r.id and c.action='CLAIM' and not exists(select from inventory.movements rev where rev.reverses=m.id))
        else exists(select from award_cloud.logs x where x.record_id=r.id and x.claim_type=which) end)
      and (query_text='' or position(query_text in lower(concat_ws(chr(31),r.employee_name,r.employee_no,
        r.department,r.prize_name,l.actual_receiver,l.actual_receiver_no,l.staff_name,l.remark)))>0)
    union all
    -- Filter a person, not their individual awards. Page boundaries never
    -- truncate that person's remaining prizes.
    select r.employee_no,null::bigint,false,sum(r.quantity),min(r.department),min(r.employee_name)
    from roster r join people p using(employee_no)
    where tab='waiting' and r.status='WAITING'
      and (which='' or which=case when p.conflict then 'CONFLICT' when p.taken then 'PART' else 'NONE' end)
    group by r.employee_no
    having (dept='' or bool_or(r.department=dept)) and (query_text='' or
      bool_or(position(query_text in lower(concat_ws(chr(31),r.employee_no,r.employee_name,r.department,r.prize_name)))>0))
    union all
    select employee_no,id,false,quantity::bigint,null,null from changes
    where (dept='' or department=dept) and (which='' or action=which)
      and (query_text='' or position(query_text in lower(concat_ws(chr(31),employee_no,employee_name,department,
        prize_name,receiver,receiver_no,actor,reason,staff,movement_id)))>0)
  ), totals as (
    select count(*) total,coalesce(sum(units),0) quantity,count(distinct employee_no) people,
      least(requested,greatest(1,(count(*)+per_page-1)/per_page)) page from candidates
  ), picked as materialized (
    select * from candidates order by staged,sort_dept,sort_name,
      case when staged then id else -id end,employee_no
    limit case when not exporting then per_page end
    offset case when exporting then 0 else (select (page-1)*per_page from totals) end
  ), details as (
    select k.*,to_jsonb(r)-'blank'||jsonb_build_object('conflict',p.conflict)||
      case when exporting and tab='winners' then '{}'::jsonb else jsonb_build_object(
      'claim_type',l.claim_type,'actual_receiver',l.actual_receiver,'actual_receiver_no',l.actual_receiver_no,
      'claim_mode',l.claim_mode,'claim_batch_id',l.claim_batch_id,'staff_name',l.staff_name,'remark',l.remark,
      'pickup_department',b.pickup_department,'can_undo',l.id is not null and m.id is not null,
      'manual_claim',c.id is not null) end payload
    from picked k join roster r on r.id=k.id and (r.status='PENDING')=k.staged
    join people p on p.employee_no=k.employee_no
    left join award_cloud.logs l on not k.staged and l.record_id=k.id
    left join award_cloud.batches b on b.id=l.claim_batch_id
    left join inventory.movements m on l.id is not null and m.record_id=k.id and m.kind='CLAIM'
      and not exists(select from inventory.movements rev where rev.reverses=m.id)
    left join inventory.claim_adjustments c on c.movement_id=m.id and c.action='CLAIM'
    where tab in ('winners','issued')
    union all
    select k.*,jsonb_build_object('employee_no',k.employee_no,'employee_name',string_agg(distinct r.employee_name,' / '),
      'department',coalesce(string_agg(distinct nullif(r.department,''),' / '),''),
      'quantity',k.units,'partial',p.taken and not p.conflict,'conflict',p.conflict,
      'prizes',string_agg(r.prize_name||' × '||r.quantity,'、' order by r.id desc),
      'records',jsonb_agg(to_jsonb(r)-'blank' order by r.id desc))
    from picked k join people p using(employee_no) join roster r using(employee_no)
    where tab='waiting' and r.status='WAITING'
    group by k.employee_no,k.id,k.staged,k.units,k.sort_dept,k.sort_name,p.taken,p.conflict
    union all
    select k.*,jsonb_build_object('id',c.id,'record_id',c.record_id,'employee_name',c.employee_name,
      'employee_no',c.employee_no,'department',c.department,'prize_name',c.prize_name,'quantity',c.quantity,
      'action',c.action,'actor',c.actor,'reason',c.reason,'movement_id',c.movement_id,'created_at',c.created_at,
      'activity_status',c.activity_status,'actual_receiver',c.receipt->>'actual_receiver',
      'actual_receiver_no',c.receipt->>'actual_receiver_no','original_staff',c.receipt->>'staff_name',
      'original_time',c.receipt->>'created_time','original_batch',c.receipt->>'claim_batch_id',
      'original_remark',c.receipt->>'remark')
    from picked k join inventory.claim_adjustments c on c.id=k.id where tab='history' and c.activity_id=ev
  ), depts as (
    select department from roster where (tab='winners' and not blank) or
      (tab='issued' and status='CLAIMED') or (tab='waiting' and status='WAITING')
    union select department from changes
  ), batches as (
    select prize_name name,count(*) records,sum(quantity) quantity,min(id) first_id
    from roster where tab='winners' and status='PENDING' group by prize_name
  )
  select to_jsonb(t)||jsonb_build_object(
    'rows',coalesce((select jsonb_agg(payload order by staged,sort_dept,sort_name,
      case when staged then id else -id end,employee_no) from details),'[]'),
    'summary',to_jsonb(s)||to_jsonb(q)||jsonb_build_object('alerts',s.conflicts+s.mixed_dept+
      (select n from alerts)+(select count(*) from people where tab='winners' and employee_no ~* '^[0-9]+[.][0-9]+|^[0-9]+e[+-]?[0-9]+$')),
    'departments',coalesce((select jsonb_agg(department order by department) from depts where department<>''),'[]'),
    'groups',coalesce((select jsonb_agg(to_jsonb(b) order by first_id) from batches b),'[]'))
    into answer from totals t cross join summary s cross join quantities q;
  return answer;
end $$;
revoke all on function inventory.roster_page(bigint,jsonb,boolean) from public,anon,authenticated;
grant execute on function inventory.roster_page(bigint,jsonb,boolean) to service_role;

-- The gateway forwards JSON on POST. Keep search terms out of the URL.
alter function award_cloud.prize_cloud_dispatch(text,text,jsonb,text,text) rename to dispatch_before_roster_pages;
create function award_cloud.prize_cloud_dispatch(p_method text,p_path text,p_body jsonb default '{}',p_session text default '',p_ip text default '')
returns jsonb language plpgsql security invoker set search_path=pg_catalog,pg_temp as $$
declare access_role text; answer jsonb;
begin
  if p_method is distinct from 'POST' or p_path !~ '^/activities/[0-9]+/roster-(page|export)$' then
    return award_cloud.dispatch_before_roster_pages(p_method,p_path,p_body,p_session,p_ip);
  end if;
  select u.role into access_role from award_cloud.users u join award_cloud.sessions s on s.user_id=u.id
    where s.token_hash=encode(extensions.digest(p_session,'sha256'),'hex') and s.expires_at>now() and s.version=u.token_version;
  if not found then return jsonb_build_object('status',401,'body',jsonb_build_object('message','请重新登录')); end if;
  if access_role not in ('ADMIN','SUPER_ADMIN') then
    return jsonb_build_object('status',403,'body',jsonb_build_object('message','仅管理员可查看名单')); end if;
  answer:=inventory.roster_page(split_part(p_path,'/',3)::bigint,p_body,p_path like '%/roster-export');
  return jsonb_build_object('status',200,'body',answer);
exception
  when raise_exception or numeric_value_out_of_range or invalid_text_representation then
    return jsonb_build_object('status',400,'body',jsonb_build_object('message','请核对活动及名单查询参数'));
end $$;
revoke all on function award_cloud.prize_cloud_dispatch(text,text,jsonb,text,text) from public,anon,authenticated;
grant execute on function award_cloud.prize_cloud_dispatch(text,text,jsonb,text,text) to service_role;
