-- A mailing batch has a private allowlist independent of awards and shop orders.
set local lock_timeout = '5s';
create table inventory.mail_batches (
  id bigint generated always as identity primary key,
  name text not null check (length(name) between 1 and 80 and name=btrim(name) and name !~ '[[:cntrl:]]'),
  token text not null unique default encode(extensions.gen_random_bytes(24),'hex') check(token ~ '^[a-f0-9]{48}$'),
  active boolean not null default true,
  revision integer not null default 1,
  created_at timestamptz not null default clock_timestamp(),
  changed_by bigint,
  changed_at timestamptz not null default clock_timestamp()
);
create unique index mail_batch_name on inventory.mail_batches(lower(name));

create table inventory.mail_members (
  id bigint generated always as identity primary key,
  batch_id bigint not null references inventory.mail_batches(id),
  employee_no text not null check(length(employee_no) between 1 and 48 and employee_no=btrim(employee_no)
    and employee_no !~ '[[:cntrl:]]'),
  employee_name text not null check(length(employee_name) between 1 and 60 and employee_name=btrim(employee_name)
    and employee_name !~ '[[:cntrl:]]'),
  department text not null default '' check(length(department)<=100 and department !~ '[[:cntrl:]]'),
  edit_key text not null default encode(extensions.gen_random_bytes(24),'hex'),
  revision integer not null default 1,
  recipient text, phone text, region text, address text,
  submitted_at timestamptz,
  request_id uuid,
  unique(batch_id,employee_no),
  check ((submitted_at is null and request_id is null and recipient is null and phone is null and region is null and address is null)
    or (submitted_at is not null and request_id is not null and recipient is not null and phone is not null
      and region is not null and address is not null and length(recipient) between 1 and 60
      and phone ~ '^1[3-9][0-9]{9}$' and length(region) between 2 and 100 and length(address) between 2 and 200))
);
create index mail_batch_progress on inventory.mail_members(batch_id,submitted_at,id);
-- Operations are traceable without duplicating addresses, tokens or mobile numbers in logs.
create table inventory.mail_actions (
  id bigint generated always as identity primary key,
  batch_id bigint not null references inventory.mail_batches(id),
  member_id bigint,
  actor_id bigint not null,
  action text not null,
  affected integer not null default 0,
  created_at timestamptz not null default clock_timestamp()
);
create index mail_batch_actions on inventory.mail_actions(batch_id,id desc);
alter table inventory.mail_batches enable row level security;
alter table inventory.mail_members enable row level security;
alter table inventory.mail_actions enable row level security;
create policy mail_batch_service on inventory.mail_batches for all to service_role using (true) with check (true);
create policy mail_member_service on inventory.mail_members for all to service_role using (true) with check (true);
create policy mail_action_service on inventory.mail_actions for all to service_role using (true) with check (true);
revoke all on inventory.mail_batches,inventory.mail_members,inventory.mail_actions from public,anon,authenticated;
revoke all on sequence inventory.mail_batches_id_seq,inventory.mail_members_id_seq,inventory.mail_actions_id_seq from public,anon,authenticated;
grant select,insert,update on inventory.mail_batches to service_role;
grant select,insert,update,delete on inventory.mail_members to service_role;
grant insert on inventory.mail_actions to service_role;
grant usage,select on sequence inventory.mail_batches_id_seq,inventory.mail_members_id_seq,inventory.mail_actions_id_seq to service_role;

create function inventory.mail_text(p jsonb, field_name text, longest int, shortest int default 1)
returns text language plpgsql immutable security invoker set search_path=pg_catalog,pg_temp as $$
declare v text:=btrim(p->>field_name,E' \n\r\t　');
begin
  if shortest=0 and not p ? field_name then return ''; end if;
  if jsonb_typeof(p->field_name) is distinct from 'string' or length(v) not between shortest and longest
      or v ~ '[[:cntrl:]]' then
    raise exception '请核对必填信息和字数，字段中不能含换行或控制字符';
  end if;
  return v;
end $$;

create function inventory.mail_import(bid bigint, entries jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  n int:=0; added int:=0;
  row_data jsonb; m inventory.mail_members; who text; eno text; dept text;
begin
  if jsonb_typeof(entries) is distinct from 'array' or jsonb_array_length(entries) not between 1 and 1000 then
    raise exception '每次可导入 1 至 1000 行名单';
  end if;
  -- The caller locks the batch first. Conflicting IDs roll back the entire import.
  for row_data in select value from jsonb_array_elements(entries) loop
    n:=n+1;
    begin
      who:=inventory.mail_text(row_data,'employeeName',60);
      eno:=inventory.mail_text(row_data,'employeeNo',48);
      dept:=inventory.mail_text(row_data,'department',100,0);
    exception when raise_exception then
      raise exception '名单第 % 条的姓名、工号或部门格式不正确，整批未导入',n;
    end;
    select * into m from inventory.mail_members where batch_id=bid and employee_no=eno;
    if found then
      if m.employee_name<>who or (dept<>'' and m.department<>'' and m.department<>dept) then
        raise exception '名单第 % 条工号与已有姓名或部门冲突，整批未导入',n;
      end if;
      if m.department='' and dept<>'' then
        update inventory.mail_members set department=dept,revision=revision+1 where id=m.id;
      end if;
    else
      insert into inventory.mail_members(batch_id,employee_no,employee_name,department)
        values(bid,eno,who,dept);
      added:=added+1;
    end if;
  end loop;
  return jsonb_build_object('added',added,'existing',n-added);
end $$;

create function inventory.mail_list()
returns jsonb language sql stable security invoker set search_path=pg_catalog,inventory,pg_temp as $$
  select coalesce(jsonb_agg(to_jsonb(summary) order by id desc),'[]') from (
    select b.id,b.name,b.active,b.revision,b.created_at,count(m.id) as total,count(m.submitted_at) as registered
    from inventory.mail_batches b left join inventory.mail_members m on m.batch_id=b.id
    group by b.id
  ) summary
$$;

create function inventory.mail_roster(bid bigint,p jsonb)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  term text:=lower(left(btrim(coalesce(p->>'keyword','')),100));
  state text:=coalesce(p->>'status','');
  page_no int:=inventory.whole(coalesce(p->>'page','1'),1,1000000);
begin
  return (
    with filtered as materialized (
      select m.id from inventory.mail_members m where m.batch_id=bid
      and (state='' or (state='WAITING' and m.submitted_at is null) or (state='REGISTERED' and m.submitted_at is not null))
      and (term='' or position(term in lower(concat_ws(' ',m.employee_name,m.employee_no,m.department)))>0)
    ), page as (
      select m.id,m.employee_name,m.employee_no,m.department,m.revision,m.submitted_at,
        case when m.phone is not null then left(m.phone,3)||'****'||right(m.phone,4) end as masked_phone
      from (select id from filtered order by id limit 30 offset (page_no-1)*30) f
        join inventory.mail_members m on m.id=f.id
    )
    select jsonb_build_object('total',(select count(*) from filtered),
      'items',coalesce(jsonb_agg(to_jsonb(page) order by id),'[]'),
      'count',(select count(*) from inventory.mail_members where batch_id=bid),
      'registered',(select count(*) from inventory.mail_members where batch_id=bid and submitted_at is not null))
    from page
  );
end $$;

create function inventory.mail_admin(p_path text,p jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,extensions,pg_temp as $$
declare
  b inventory.mail_batches; m inventory.mail_members;
  bid bigint:=(p->>'batchId')::bigint;
  actor bigint:=current_setting('inventory.actor_id')::bigint;
  action text:=split_part(p_path,'/',4); result jsonb; n int:=0; label text;
begin
  if action='create' then
    label:=inventory.mail_text(p,'name',80);
    insert into inventory.mail_batches(name,changed_by) values(label,actor) on conflict do nothing returning * into b;
    if not found then raise exception '同名登记批次已存在，请刷新后选择该批次'; end if;
    bid:=b.id;
    result:=jsonb_build_object('id',bid);
  else
    if action in ('list','share','shipping-list','detail') then
      select * into b from inventory.mail_batches where id=bid for share;
    else
      select * into b from inventory.mail_batches where id=bid for update;
    end if;
    if not found then raise exception '未找到登记批次，请刷新'; end if;
    if action='list' then
      return inventory.mail_roster(bid,p)||jsonb_build_object('active',b.active,'revision',b.revision);
    elsif action='share' then
      if not b.active then raise exception '登记已暂停，请先重新开放'; end if;
      return jsonb_build_object('token',b.token,'revision',b.revision);
    elsif action='shipping-list' then
      -- One statement is one snapshot. Never include link credentials or authorization keys.
      select coalesce(jsonb_agg(jsonb_build_object('employee_name',employee_name,'employee_no',employee_no,
          'department',department,'recipient',recipient,'phone',phone,'region',region,'address',address,
          'submitted_at',submitted_at) order by department,employee_name,id),'[]')
        into result from inventory.mail_members
        where batch_id=bid and submitted_at is not null;
      n:=jsonb_array_length(result);
    elsif action in ('reset','open','close') then
      if (p->>'revision')::int is distinct from b.revision then raise exception '登记设置已变化，请刷新'; end if;
      if action='reset' and not b.active then raise exception '请先开放登记再重置链接'; end if;
      update inventory.mail_batches set
        token=case when action='reset' then encode(extensions.gen_random_bytes(24),'hex') else token end,
        active=case when action='reset' then active else action='open' end,
        changed_at=clock_timestamp(),changed_by=actor,revision=revision+1 where id=bid returning * into b;
      result:=jsonb_build_object('revision',b.revision,'active',b.active);
      if action='reset' then result:=result||jsonb_build_object('token',b.token); end if;
    elsif action='import' then
      result:=inventory.mail_import(bid,p->'rows');
      n:=(result->>'added')::int;
    elsif action in ('detail','return','remove') then
      select * into m from inventory.mail_members where id=(p->>'memberId')::bigint and batch_id=bid for update;
      if not found or m.revision is distinct from (p->>'revision')::int then
        raise exception '登记记录已变化，请刷新核对'; end if;
      if action='remove' then
        if m.submitted_at is not null then raise exception '已登记的员工不能直接移出名单'; end if;
        delete from inventory.mail_members where id=m.id;
        result:='{}'; n:=1;
      elsif m.submitted_at is null then
        raise exception '该员工尚未登记地址';
      elsif action='detail' then
        result:=jsonb_build_object('recipient',m.recipient,'phone',m.phone,'region',m.region,'address',m.address,
          'submitted_at',m.submitted_at);
        n:=1;
      else
        update inventory.mail_members set recipient=null,phone=null,region=null,address=null,submitted_at=null,
          request_id=null,revision=revision+1,edit_key=encode(extensions.gen_random_bytes(24),'hex') where id=m.id;
        result:='{}'; n:=1;
      end if;
    else raise exception '无此管理操作';
    end if;
  end if;
  insert into inventory.mail_actions(batch_id,member_id,actor_id,action,affected) values(bid,m.id,actor,action,n);
  return result;
end $$;

create function inventory.mail_public(p_path text,p jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,extensions,pg_temp as $$
declare
  b inventory.mail_batches; m inventory.mail_members; who text; eno text;
  recipient_name text; mobile text; district text; line text;
  permit text; submission uuid;
begin
  select * into b from inventory.mail_batches where token=p->>'token' for share;
  if not found then
    return jsonb_build_object('status',403,'body',jsonb_build_object('message','登记链接无效或已更新，请联系管理员获取新链接'));
  end if;
  if not b.active then
    return jsonb_build_object('status',403,'body',jsonb_build_object('message','本批邮寄登记已暂停，请联系管理员'));
  end if;
  if p_path='/public/mailing/info' then
    return jsonb_build_object('status',200,'body',jsonb_build_object('name',b.name));
  end if;

  who:=inventory.mail_text(p,'employeeName',60);
  eno:=inventory.mail_text(p,'employeeNo',48);
  select * into m from inventory.mail_members where batch_id=b.id and employee_no=eno and employee_name=who for update;
  if not found then
    return jsonb_build_object('status',403,'body',jsonb_build_object('message','姓名和工号与本批名单不匹配，请核对或联系管理员'));
  end if;
  -- Bound to this member and current link revision. A returned form also rotates the member's key.
  permit:=encode(extensions.digest(m.edit_key||':'||b.token||':'||b.revision::text,'sha256'),'hex');
  if p_path='/public/mailing/verify' then
    return jsonb_build_object('status',200,'body',case when m.submitted_at is not null
      then jsonb_build_object('registered',true)
      else jsonb_build_object('registered',false,'permit',permit) end);
  end if;
  if p_path<>'/public/mailing/submit' or permit is distinct from (p->>'permit') then
    return jsonb_build_object('status',403,'body',jsonb_build_object('message','登记信息已变化，请重新核验姓名和工号'));
  end if;
  if coalesce(p->>'requestId','') !~ '^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$' then
    raise exception '请重新核验后再提交'; end if;
  submission:=(p->>'requestId')::uuid;
  recipient_name:=inventory.mail_text(p,'recipient',60);
  mobile:=inventory.mail_text(p,'phone',11,11);
  district:=inventory.mail_text(p,'region',100,2);
  line:=inventory.mail_text(p,'address',200,2);
  if mobile !~ '^1[3-9][0-9]{9}$' then raise exception '请填写正确的 11 位手机号'; end if;
  if (district||line) ~ '[@＠]' then raise exception '请填写实物收件地址，不能使用邮箱'; end if;
  if length(regexp_replace(district,'[[:space:]　/／,，]+','','g'))<2 then
    raise exception '请填写省、市、区或县'; end if;
  if regexp_replace(district,'[[:space:]　/／,，]+','','g')=regexp_replace(line,'[[:space:]　/／,，]+','','g') then
    raise exception '请补充街道、楼栋和门牌等详细地址'; end if;
  if m.submitted_at is not null then
    if (m.request_id,m.recipient,m.phone,m.region,m.address) is distinct from (submission,recipient_name,mobile,district,line) then
      raise exception '本批次已登记，请勿重复提交。如需更改请联系管理员退回重填';
    end if;
  else
    update inventory.mail_members set recipient=recipient_name,phone=mobile,region=district,address=line,
      submitted_at=clock_timestamp(),request_id=submission,revision=revision+1 where id=m.id;
  end if;
  return jsonb_build_object('status',200,'body',jsonb_build_object('registered',true));
end $$;

revoke all on function inventory.mail_text(jsonb,text,int,int),inventory.mail_import(bigint,jsonb),
  inventory.mail_list(),inventory.mail_roster(bigint,jsonb),inventory.mail_admin(text,jsonb),inventory.mail_public(text,jsonb)
  from public,anon,authenticated;
grant execute on function inventory.mail_text(jsonb,text,int,int),inventory.mail_import(bigint,jsonb),
  inventory.mail_list(),inventory.mail_roster(bigint,jsonb),inventory.mail_admin(text,jsonb),inventory.mail_public(text,jsonb)
  to service_role;

create or replace function award_cloud.prize_cloud_dispatch(p_method text,p_path text,p_body jsonb default '{}',p_session text default '',p_ip text default '')
returns jsonb language plpgsql security invoker set search_path=pg_catalog,award_cloud,extensions,pg_temp as $$
declare
  u award_cloud.users; answer jsonb; event_id bigint; a award_cloud.activities;
  is_ticket boolean; is_public boolean; response jsonb;
  code_token text; single_match boolean; batch_match boolean;
begin
  if p_path='/health' and p_method='GET' then
    return jsonb_build_object('status',200,'body',jsonb_build_object('ok',true,'version','3.4.0-inventory'));
  end if;
  if (p_path='/auth/login' and p_method='POST')
    or (p_path ~ '^/cards/public/([a-f0-9]{48}|default)$' and p_method='GET')
    or (p_path ~ '^/cards/public/([a-f0-9]{48}|default)/query$' and p_method='POST') then
    return award_cloud.prize_v2_dispatch(p_method,p_path,p_body,p_session,p_ip);
  end if;
  -- A shared office network can fetch several photo batches per visit. Keep those
  -- requests independent of live check-in and other inventory operations.
  if not (case when p_path like '/public/shop/%' then
    award_cloud.allowed('shop-read:'||coalesce(p_ip,''),600)
    when p_path='/public/mailing/verify' then award_cloud.allowed('mail-check:'||coalesce(p_ip,''),30)
    when p_path='/public/mailing/submit' then award_cloud.allowed('mail-write:'||coalesce(p_ip,''),45)
    when p_path like '/public/mailing/%' then award_cloud.allowed('mail-read:'||coalesce(p_ip,''),120)
    else award_cloud.allowed('inventory:'||coalesce(p_ip,''),180) end) then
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
    if p_method='POST' and p_path in ('/public/mailing/info','/public/mailing/verify','/public/mailing/submit') then
      return inventory.mail_public(p_path,p_body);
    elsif p_method='POST' and p_path in ('/public/shop/catalog','/public/shop/images','/public/shop/apply','/public/shop/requests') then
      -- All public reads and writes require a live link. Rotation serializes with in-flight requests.
      perform 1 from inventory.shop_access where singleton and token=p_body->>'token' for share;
      if not found then
        return jsonb_build_object('status',403,'body',jsonb_build_object('message','橱窗链接无效或已更新，请向管理员索取新链接')); end if;
      if p_path='/public/shop/apply' and not award_cloud.allowed('shop-apply:'||coalesce(p_ip,''),90) then
        return jsonb_build_object('status',429,'body',jsonb_build_object('message','提交过于频繁，请稍后再试')); end if;
      answer:=inventory.shop_public(p_path,p_body);
    elsif is_ticket and p_path like '/claim-codes/%' then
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
    elsif p_method='GET' and p_path='/inventory/mailing/batches' then
      answer:=inventory.mail_list();
    elsif p_method='POST' and p_path in (
      '/inventory/mailing/create','/inventory/mailing/share','/inventory/mailing/reset','/inventory/mailing/open',
      '/inventory/mailing/close','/inventory/mailing/import','/inventory/mailing/list','/inventory/mailing/shipping-list',
      '/inventory/mailing/detail','/inventory/mailing/return','/inventory/mailing/remove') then
      answer:=inventory.mail_admin(p_path,p_body);
    elsif p_method='GET' and p_path='/inventory/shop/link' then
      select jsonb_build_object('token',token) into answer from inventory.shop_access where singleton;
    elsif p_method='POST' and p_path='/inventory/shop/reset' then
      answer:=inventory.shop_reset(p_body);
    elsif p_method='POST' and p_path='/inventory/shop/images' then
      answer:=inventory.shop_images_for(p_body,true);
    elsif p_method='POST' and p_path='/inventory/shop/configure' then
      answer:=inventory.shop_configure(p_body);
    elsif p_method='POST' and p_path='/inventory/shop/requests' then
      answer:=inventory.shop_inbox(p_body);
    elsif p_method='POST' and p_path='/inventory/shop/review' then
      answer:=inventory.shop_review(p_body);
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
