-- Card queries, protected release of each password, and explicit employee confirmation.
-- All card changes stay under the existing service-only RPC; physical claims are unchanged.
set local lock_timeout = '5s';

alter table award_cloud.card_batches
  add column opens_at timestamptz,
  add column closes_at timestamptz,
  add column published_at timestamptz,
  add column revision integer not null default 1,
  add constraint card_window_valid check (opens_at is null or closes_at is null or opens_at < closes_at),
  alter column enabled set default false;
update award_cloud.card_batches set published_at=created_at;

-- Keep first_viewed_at as the historical "first successful query" for dashboard compatibility.
-- An old response already contained the password. Lock that allocation without inventing a view or receipt.
alter table award_cloud.cards
  add column employee_no_key text,
  add column number_key text,
  add column password_key text,
  add column card_last4 text,
  add column secret_issued_at timestamptz,
  add column viewed_at timestamptz,
  add column confirmed_at timestamptz,
  add column legacy boolean not null default false,
  add column revision integer not null default 1,
  add constraint card_status_order check (
    (secret_issued_at is null or (first_viewed_at is not null and secret_issued_at>=first_viewed_at))
    and (viewed_at is null or (secret_issued_at is not null and viewed_at>=secret_issued_at))
    and (confirmed_at is null or (viewed_at is not null and confirmed_at>=viewed_at))
  );

create function award_cloud.card_tag(k text, kind text, val text)
returns text language sql immutable strict security invoker set search_path=pg_catalog,extensions,pg_temp as $$
  select encode(extensions.hmac(convert_to(kind||':'||upper(regexp_replace(val,'[[:space:]-]+','','g')),'UTF8'),decode(k,'hex'),'sha256'),'hex')
$$;
create function award_cloud.card_identity(k text, nm text, num text)
returns text language sql stable strict security invoker set search_path=pg_catalog,extensions,pg_temp as $$
  select encode(extensions.hmac(convert_to(jsonb_build_array(nm,num)::text,'UTF8'),decode(k,'hex'),'sha256'),'hex')
$$;

create function award_cloud.card_suffix(v text)
returns text language sql immutable strict security invoker set search_path=pg_catalog,pg_temp as $$
  select case when length(v)>4 then right(v,4) else '••••' end
$$;

do $$
declare k text;
begin
  select value into strict k from award_cloud.settings where name='card_key';
  with decoded as materialized (
    select c.id, extensions.pgp_sym_decrypt(c.card_data,k)::jsonb j from award_cloud.cards c
  )
  update award_cloud.cards c set
    employee_no_key=award_cloud.card_identity(k,'',upper(d.j->>'employeeNo')),
    number_key=award_cloud.card_tag(k,'number',d.j->>'cardNumber'),
    password_key=award_cloud.card_tag(k,'pin',d.j->>'cardPassword'),
    card_last4=award_cloud.card_suffix(d.j->>'cardNumber'),
    legacy=c.first_viewed_at is not null,
    secret_issued_at=c.first_viewed_at
  from decoded d where d.id=c.id;
end $$;
alter table award_cloud.cards
  alter column number_key set not null,
  alter column password_key set not null,
  alter column employee_no_key set not null,
  alter column card_last4 set not null,
  add constraint cards_distinct_number unique(number_key),
  add constraint cards_distinct_password unique(password_key);
create index card_batch_employee_no on award_cloud.cards(batch_id,employee_no_key);

alter table award_cloud.card_query_logs add column action text not null default 'QUERY'
  check (action in ('QUERY','DISCOVER','REVEAL','VIEWED','CONFIRM'));

-- Audit assignment edits without copying any card number or password into the log.
create table award_cloud.card_changes (
  id bigint generated always as identity primary key,
  card_id bigint not null references award_cloud.cards(id),
  actor_id bigint not null, changed_at timestamptz not null default clock_timestamp(),
  previous_employee_hash text not null, new_employee_hash text not null,
  previous_queried_at timestamptz, previous_revision integer not null,
  unique(card_id,previous_revision)
);
alter table award_cloud.card_changes enable row level security;
revoke all on award_cloud.card_changes from public,anon,authenticated;
grant insert,select on award_cloud.card_changes to service_role;
create policy card_changes_service_only on award_cloud.card_changes for all to service_role using (true) with check (true);
grant usage,select on sequence award_cloud.card_changes_id_seq to service_role;

create function award_cloud.card_phase(b award_cloud.card_batches, at_time timestamptz)
returns text language sql immutable security invoker set search_path=pg_catalog,pg_temp as $$
  select case when b.published_at is null then 'DRAFT'
    when b.closes_at is not null and at_time>=b.closes_at then 'ENDED'
    when not b.enabled then 'PAUSED'
    when b.opens_at is not null and at_time<b.opens_at then 'SCHEDULED'
    else 'OPEN' end
$$;
create function award_cloud.card_state(c award_cloud.cards)
returns text language sql immutable security invoker set search_path=pg_catalog,pg_temp as $$
  select case when c.confirmed_at is not null then 'CONFIRMED'
    when c.viewed_at is not null then 'VIEWED'
    when c.first_viewed_at is not null then 'QUERIED' else 'UNQUERIED' end
$$;
create function award_cloud.card_summary(c award_cloud.cards)
returns jsonb language sql stable security invoker set search_path=pg_catalog,pg_temp as $$
  select jsonb_build_object('id',c.id,'cardLast4',c.card_last4,'status',award_cloud.card_state(c),
    'queriedAt',c.first_viewed_at,'viewedAt',c.viewed_at,'confirmedAt',c.confirmed_at)
$$;

-- New allocations must fit both employee forms. Preserve the exact case and leading zeros.
create function award_cloud.card_user_error(nm text, num text)
returns text language sql immutable security invoker set search_path=pg_catalog,pg_temp as $$
  select case
    when coalesce(nm,'')='' or length(nm)>100 or nm ~ '[[:cntrl:]]' then '姓名为空、含控制符或超过 100 字'
    when nm in ('示例员工','示例姓名','姓名','员工姓名','请填写姓名','样例员工','员工示例')
      or num in ('示例工号','工号','员工工号','请填写工号') then '请删除示例行或替换示例姓名和工号'
    when coalesce(num,'') !~ '^[A-Za-z0-9]([A-Za-z0-9_-]{0,78}[A-Za-z0-9])?$'
      or num ~ '^0+$' or num ~* '^[0-9]+e[+-]?[0-9]+$'
      or upper(num) in ('NULL','N/A','NAN','UNDEFINED','NONE','NIL','NA','N-A','N_A','UNKNOWN','TBD','INFINITY') then '工号异常，请用文本填写完整工号，保留前导零'
    else null end
$$;

create function award_cloud.card_batch_name(raw_name text, except_id bigint default null)
returns text language plpgsql security invoker set search_path=pg_catalog,award_cloud,pg_temp as $$
declare v text:=btrim(raw_name);
begin
  if coalesce(v,'')='' or length(v)>120 or v ~ '[[:cntrl:]]' then raise exception '请填写 1 至 120 字的批次名称'; end if;
  if exists(select 1 from card_batches where lower(btrim(name))=lower(v) and id is distinct from except_id)
    then raise exception '批次名称已存在，请更换名称'; end if;
  return v;
end $$;

-- /preview and final import use the same set-based validation. Preview never persists rows.
create function award_cloud.card_import(p jsonb, preview boolean)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,award_cloud,extensions,pg_temp as $$
declare
  k text; bname text; report jsonb; bid bigint; nr integer;
begin
  if jsonb_typeof(p->'rows') is distinct from 'array' then raise exception '请选择京东卡分配名单'; end if;
  nr:=jsonb_array_length(p->'rows');
  if nr not between 1 and 10000 then raise exception '请导入 1 至 10000 行记录'; end if;
  if not preview then
    -- Serialize commits only. A simultaneous import cannot sidestep the second validation.
    perform pg_advisory_xact_lock(hashtextextended('jd-card:batch-write',0));
  end if;
  bname:=card_batch_name(p->>'name');
  select value into strict k from settings where name='card_key';
  with items as materialized (
    select case when r->>'rowNumber' ~ '^[1-9][0-9]{0,6}$' then (r->>'rowNumber')::int else n+1 end line,
      btrim(r->>'employeeName') nm,btrim(r->>'employeeNo') num,
      btrim(r->>'cardNumber') cn,btrim(r->>'cardPassword') pw,
      coalesce(jsonb_typeof(r->'employeeNo')='string' and jsonb_typeof(r->'employeeName')='string'
        and jsonb_typeof(r->'cardNumber')='string' and jsonb_typeof(r->'cardPassword')='string',false) as_text
    from jsonb_array_elements(p->'rows') with ordinality t(r,n)
  ), fingerprints as materialized (
    select i.*,card_tag(k,'number',cn) nk,card_tag(k,'pin',pw) pk from items i
  ), checked as (
    select f.*,
      count(*) over(partition by nk)>1 dup_number,
      count(*) over(partition by pk)>1 dup_pin,
      min(jsonb_build_array(nm,num)::text) over(partition by upper(num))<>max(jsonb_build_array(nm,num)::text) over(partition by upper(num)) as conflict
    from fingerprints f
  ), findings as materialized (
    select t.line, array_remove(array[
      case when not t.as_text then '姓名、工号、卡号和卡密请用文本格式' end,
      card_user_error(t.nm,t.num),
      case when t.conflict then '同一工号对应不同姓名或写法' end,
      case when coalesce(t.cn,'')='' or coalesce(t.pw,'')='' then '卡号或卡密为空' end,
      case when length(t.cn)>256 or length(t.pw)>256 or t.cn ~ '[[:cntrl:]]' or t.pw ~ '[[:cntrl:]]'
        or regexp_replace(t.cn,'[[:space:]-]+','','g')='' or regexp_replace(t.pw,'[[:space:]-]+','','g')=''
        then '卡号或卡密格式异常' end,
      case when t.cn in ('卡号','请替换卡号','替换为卡号','示例卡号','请填写卡号')
             or t.pw in ('卡密','请替换卡密','替换为卡密','示例卡密','请填写卡密') then '请替换示例卡号和卡密' end,
      case when t.cn ~* '^[0-9]+([.][0-9]+)?e[+-]?[0-9]+$' or t.pw ~* '^[0-9]+([.][0-9]+)?e[+-]?[0-9]+$'
        then '卡号或卡密疑似科学计数，请从原始资料重新复制为文本' end,
      case when t.dup_number then '文件内卡号重复' end,
      case when t.dup_pin then '文件内卡密重复' end,
      case when nc.id is not null then '卡号已在系统中存在' end,
      case when pc.id is not null then '卡密已在系统中存在' end
    ],null) issues
    from checked t left join cards nc on nc.number_key=t.nk left join cards pc on pc.password_key=t.pk
  ), invalid as materialized (
    select line, array_to_string(issues,'、') reason from findings where cardinality(issues)>0
  )
  select jsonb_build_object('total',nr,'people',(select count(distinct num) from items),
    'invalid',(select count(*) from invalid),
    'errors',coalesce((select jsonb_agg(x order by x.line) from (select * from invalid order by line limit 100) x),'[]'),
    'samples',coalesce((select jsonb_agg(x order by x.line) from
      (select line,nm as name,num as "employeeNo",card_suffix(cn) as "last4" from items order by line limit 10) x),'[]'))
  into report;
  if preview then return report; end if;
  if (report->>'invalid')::int>0 then
    raise exception '第 % 行%（共 % 行异常，整批未导入）',report#>>'{errors,0,line}',report#>>'{errors,0,reason}',report->>'invalid';
  end if;
  insert into card_batches(name,enabled) values(bname,false) returning id into bid;
  insert into cards(batch_id,employee_hash,employee_no_key,card_hash,number_key,password_key,card_last4,card_data)
    select bid,card_identity(k,nm,num),card_identity(k,'',upper(num)),
      encode(hmac(convert_to(cn,'UTF8'),decode(k,'hex'),'sha256'),'hex'),
      card_tag(k,'number',cn),card_tag(k,'pin',pw),card_suffix(cn),
      pgp_sym_encrypt(jsonb_build_object('employeeName',nm,'employeeNo',num,'cardNumber',cn,'cardPassword',pw)::text,k,'cipher-algo=aes256')
    from (select btrim(r->>'employeeName') nm,btrim(r->>'employeeNo') num,btrim(r->>'cardNumber') cn,
      btrim(r->>'cardPassword') pw,n from jsonb_array_elements(p->'rows') with ordinality t(r,n)) a order by n;
  return jsonb_build_object('id',bid,'total',nr,'people',report->'people','phase','DRAFT');
end $$;

create function award_cloud.card_set_batch(bid bigint,p jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,award_cloud,pg_temp as $$
declare b card_batches; start_at timestamptz; end_at timestamptz; nm text; opt text:=p->>'action';
begin
  if opt is null or opt not in ('save','publish','pause','resume') then raise exception '请刷新后通过新版后台操作批次'; end if;
  if opt in ('save','publish') then perform pg_advisory_xact_lock(hashtextextended('jd-card:batch-write',0)); end if;
  select * into b from card_batches where id=bid for update;
  if not found then raise exception '批次不存在'; end if;
  if b.revision::text is distinct from (p->>'revision') then raise exception '批次已变化，请刷新后重试'; end if;
  start_at:=b.opens_at;
  end_at:=b.closes_at;
  nm:=b.name;
  if opt in ('save','publish') then
    if p ? 'name' then nm:=card_batch_name(p->>'name',bid); end if;
    if p ? 'opensAt' then start_at:=nullif(p->>'opensAt','')::timestamptz; end if;
    if p ? 'closesAt' then end_at:=nullif(p->>'closesAt','')::timestamptz; end if;
    if not isfinite(start_at) or not isfinite(end_at) or start_at>=end_at then
      raise exception '截止时间必须晚于开放时间';
    end if;
    if opt='save' and b.enabled and card_phase(b,clock_timestamp())='ENDED' and (end_at is null or end_at>clock_timestamp())
      then b.enabled:=false; end if;
  end if;
  if opt='publish' then
    if b.published_at is not null then raise exception '批次已发布，请刷新'; end if;
    b.published_at:=clock_timestamp();
    b.enabled:=true;
  elsif opt='resume' then
    if b.published_at is null or b.enabled then raise exception '仅可恢复暂停的批次'; end if;
    b.enabled:=true;
  elsif opt='pause' then
    if not b.enabled or b.published_at is null then raise exception '批次已暂停或尚未发布'; end if;
    b.enabled:=false;
  end if;
  if opt in ('publish','resume') and end_at<=clock_timestamp() then raise exception '截止时间已过，请先调整开放时间'; end if;
  update card_batches set name=nm,opens_at=start_at,closes_at=end_at,published_at=b.published_at,
    enabled=b.enabled,revision=revision+1 where id=bid returning * into b;
  return jsonb_build_object('id',bid,'phase',card_phase(b,clock_timestamp()),'revision',b.revision);
end $$;

create function award_cloud.card_assign(bid bigint,cid bigint,p jsonb,actor bigint)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,award_cloud,extensions,pg_temp as $$
declare
  k text; c cards; nm text:=btrim(p->>'employeeName'); num text:=btrim(p->>'employeeNo');
  v_error text; emp text; empno text; targets bigint[]; requested jsonb;
begin
  if jsonb_typeof(p->'employeeName') is distinct from 'string' or jsonb_typeof(p->'employeeNo') is distinct from 'string'
    then raise exception '姓名和工号必须为文本'; end if;
  v_error:=card_user_error(nm,num);
  if v_error is not null then raise exception '%',v_error; end if;
  -- Same lock order as employee access. Serialize conflicting edits in one batch.
  perform 1 from card_batches where id=bid for update;
  select * into c from cards where batch_id=bid and id=cid for update;
  if not found then raise exception '未在本批次找到该卡'; end if;
  if c.secret_issued_at is not null then raise exception '此卡已发出卡密，不能更改分配'; end if;
  if c.revision::text is distinct from (p->>'revision') then raise exception '分配已变化，请刷新后重试'; end if;
  select value into strict k from settings where name='card_key';
  emp:=card_identity(k,nm,num);
  empno:=card_identity(k,'',upper(num));
  if c.employee_hash=emp then raise exception '分配信息没有变化'; end if;
  targets:=array[c.id];
  if p ? 'group' then
    -- A spelling correction for an employee with several cards must not create a split identity.
    select array_agg(t.id order by t.id),jsonb_agg(jsonb_build_object('id',t.id,'revision',t.revision) order by t.id)
      into targets,requested from cards t where t.batch_id=bid and t.employee_hash=c.employee_hash and t.secret_issued_at is null;
    if requested is distinct from (p->'group') then raise exception '可修改卡片有变化，请刷新后重新核对'; end if;
  end if;
  if exists(select 1 from cards where batch_id=bid and not (id=any(targets)) and employee_no_key=empno and employee_hash<>emp)
    then raise exception '本批次同一工号对应不同姓名或写法，请核对该员工的其他卡片'; end if;
  insert into card_changes(card_id,actor_id,previous_employee_hash,new_employee_hash,previous_queried_at,previous_revision)
    select t.id,actor,t.employee_hash,emp,t.first_viewed_at,t.revision from cards t where t.id=any(targets);
  update cards t set employee_hash=emp,employee_no_key=empno,first_viewed_at=null,revision=t.revision+1,
    card_data=pgp_sym_encrypt((pgp_sym_decrypt(t.card_data,k)::jsonb ||
      jsonb_build_object('employeeName',nm,'employeeNo',num))::text,k,'cipher-algo=aes256')
    where t.id=any(targets);
  return jsonb_build_object('id',cid,'revision',c.revision+1,'updated',cardinality(targets));
end $$;

create function award_cloud.card_admin(m text,path text,p jsonb,actor bigint)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,award_cloud,extensions,pg_temp as $$
declare bid bigint; answer jsonb; k text; at_time timestamptz:=clock_timestamp();
begin
  if m='GET' and path='/cards/batches' then
    select coalesce(jsonb_agg(to_jsonb(r) order by r.id desc),'[]') into answer from (
      select b.id,b.name,b.enabled,b.revision,b.created_at,b.opens_at,b.closes_at,b.published_at,card_phase(b,at_time) phase,
        count(c.id) total, count(distinct c.employee_hash) people, count(c.first_viewed_at) queried,
        count(c.viewed_at) viewed, count(c.confirmed_at) confirmed,
        count(*) filter(where c.legacy and c.viewed_at is null) historical
      from card_batches b left join cards c on c.batch_id=b.id group by b.id
    ) r;
    return answer;
  elsif m='POST' and path in ('/cards/batches','/cards/batches/preview') then
    return card_import(p,path='/cards/batches/preview');
  end if;
  if path !~ '^/cards/batches/[0-9]+(/records(/[0-9]+)?|/qr)?$' then raise exception '未知的京东卡操作'; end if;
  bid:=split_part(path,'/',4)::bigint;
  if m='PATCH' and path ~ '/records/[0-9]+$' then
    return card_assign(bid,split_part(path,'/',6)::bigint,p,actor);
  elsif m='PATCH' and path ~ '^/cards/batches/[0-9]+$' then
    return card_set_batch(bid,p);
  end if;
  if not exists(select 1 from card_batches where id=bid) then raise exception '批次不存在'; end if;
  if m='GET' and path ~ '/qr$' then
    return (select jsonb_build_object('token',token) from card_batches where id=bid);
  elsif m='GET' and path ~ '/records$' then
    select value into strict k from settings where name='card_key';
    with decoded as materialized (
      select c.id,c.card_last4,c.first_viewed_at queried_at,c.viewed_at,c.confirmed_at,c.secret_issued_at is not null locked,
        c.legacy,c.revision,card_state(c) status,pgp_sym_decrypt(c.card_data,k)::jsonb j from cards c where c.batch_id=bid
    )
    select coalesce(jsonb_agg((to_jsonb(d)-'j')||jsonb_build_object('employee_name',j->>'employeeName','employee_no',j->>'employeeNo')
      order by j->>'employeeNo',id),'[]') into answer from decoded d;
    return answer;
  end if;
  raise exception '不支持的京东卡操作';
end $$;

create function award_cloud.card_public(op text,link text,p jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,award_cloud,extensions,pg_temp as $$
declare
  k text; emp text; b card_batches; c cards; phase text; note text;
  nm text:=btrim(p->>'employeeName'); num text:=btrim(p->>'employeeNo');
  matches jsonb; details jsonb; stamp timestamptz; receipt text;
begin
  if link<>'default' then
    select * into b from card_batches where token=link for share;
    if found then phase:=card_phase(b,clock_timestamp()); end if;
    note:=case phase when 'OPEN' then '' when 'PAUSED' then '本批次已暂停领取' when 'SCHEDULED' then '本批次尚未开放'
      when 'ENDED' then '本批次已截止' else '该领取入口尚未开放或不存在' end;
    if op='info' then
      if b.id is null or phase='DRAFT' then return jsonb_build_object('ready',false,'name','京东卡领取','message',note); end if;
      return jsonb_build_object('name',b.name,'ready',phase='OPEN','message',note,'opensAt',b.opens_at,'closesAt',b.closes_at);
    end if;
    if phase is distinct from 'OPEN' then raise exception using message=note,errcode='P4101'; end if;
  elsif op='info' then
    return jsonb_build_object('ready',exists(select 1 from card_batches bc where card_phase(bc,clock_timestamp())='OPEN'),
      'name','京东卡领取','message','暂未开放领取，请等待管理员通知。');
  elsif op<>'query' then
    raise exception '请先选择批次';
  end if;

  if coalesce(nm,'')='' or coalesce(num,'')='' or length(nm)>100 or length(num)>80 then
    raise exception using message='请完整填写姓名和工号',errcode='P4102';
  end if;
  if op='query' and p->>'flow' is distinct from '2' then
    raise exception '京东卡领取页已升级，请刷新页面后重新查询';
  end if;
  select value into strict k from settings where name='card_key';
  emp:=card_identity(k,nm,num);

  if link='default' then
    stamp:=clock_timestamp();
    if not exists(select 1 from card_batches bc where card_phase(bc,stamp)='OPEN') then
      raise exception using message='暂未开放领取，请等待管理员通知。',errcode='P4101';
    end if;
    -- Returning the employee's matching entry points does not count as a card query.
    select jsonb_agg(jsonb_build_object('name',bc.name,'token',bc.token,'opensAt',bc.opens_at,'closesAt',bc.closes_at)
      order by bc.id desc) into matches from card_batches bc
      where card_phase(bc,stamp)='OPEN' and exists(select 1 from cards t where t.employee_hash=emp and t.batch_id=bc.id);
    if matches is null then raise exception using message='姓名或工号不匹配，或无开放的卡片，请联系管理员核对',errcode='P4103'; end if;
    return jsonb_build_object('batches',matches);
  end if;

  if op='query' then
    -- Lock in ID order. Holds a share lock on the batch against concurrent reassignment and pause.
    perform t.id from cards t where t.batch_id=b.id and t.employee_hash=emp order by t.id for update;
    if not found then raise exception using message='姓名或工号不匹配，未找到卡片，请联系管理员核对',errcode='P4103'; end if;
    stamp:=clock_timestamp();
    if card_phase(b,stamp)<>'OPEN' then raise exception using message='本批次已截止',errcode='P4101'; end if;
    update cards set first_viewed_at=stamp where batch_id=b.id and employee_hash=emp and first_viewed_at is null;
    select jsonb_agg(card_summary(t) order by t.id) into matches from cards t where t.batch_id=b.id and t.employee_hash=emp;
    return jsonb_build_object('name',b.name,'opensAt',b.opens_at,'closesAt',b.closes_at,'cards',matches);
  end if;

  if coalesce(p->>'cardId','') !~ '^[0-9]{1,18}$' then raise exception '请选择本批次的卡片'; end if;
  select * into c from cards where id=(p->>'cardId')::bigint and batch_id=b.id and employee_hash=emp for update;
  if not found or c.first_viewed_at is null then
    raise exception using message='分配信息已变化，请重新查询',errcode='P4103';
  end if;
  stamp:=clock_timestamp();
  if card_phase(b,stamp)<>'OPEN' then raise exception using message='本批次已截止',errcode='P4101'; end if;
  if op='reveal' then
    if c.secret_issued_at is null then
      update cards set secret_issued_at=stamp where id=c.id returning * into c;
    end if;
    details:=pgp_sym_decrypt(c.card_data,k)::jsonb;
  end if;
  -- Stable across simultaneous devices, tied to the assigned card and initial release.
  if op in ('reveal','viewed') then
    if c.secret_issued_at is null then raise exception '请先查看卡密'; end if;
    receipt:=card_identity(k,'display:'||c.id||':'||c.revision||':'||extract(epoch from c.secret_issued_at),emp);
    if op='reveal' then
      return jsonb_build_object('cardNumber',details->>'cardNumber','cardPassword',details->>'cardPassword','receipt',receipt);
    end if;
    if p->>'receipt' is distinct from receipt then raise exception '显示回执无效，请重新查看卡密'; end if;
    if c.viewed_at is null then update cards set viewed_at=stamp where id=c.id returning * into c; end if;
  elsif op='confirm' then
    if c.viewed_at is null then raise exception '请先查看卡密再确认领取'; end if;
    if c.confirmed_at is null then update cards set confirmed_at=stamp where id=c.id returning * into c; end if;
  else
    raise exception '不支持的卡片操作';
  end if;
  return card_summary(c);
end $$;

-- Intercept only card paths, leaving the existing inventory, shop and claim dispatcher intact.
create or replace function public.prize_cloud_api(
  p_method text,p_path text,p_body jsonb default '{}',p_session text default '',p_ip text default ''
) returns jsonb language plpgsql security invoker set search_path=pg_catalog,award_cloud,extensions,pg_temp as $$
declare
  link text; op text; answer jsonb; action_name text; outcome text:='SUCCESS'; code int:=200;
  actor users; b card_batches; refs jsonb:='[]'; is_employee boolean; ids bigint[];
begin
  if p_path='/health' and p_method='GET' then
    return jsonb_build_object('status',200,'body',jsonb_build_object('ok',true,'version','3.5.0-inventory'));
  end if;
  if p_path not like '/cards/%' then
    return award_cloud.prize_cloud_dispatch(p_method,p_path,p_body,p_session,p_ip);
  end if;
  p_body:=coalesce(p_body,'{}');
  is_employee:=(p_method='GET' and p_path ~ '^/cards/public/([a-f0-9]{48}|default)$')
    or (p_method='POST' and p_path ~ '^/cards/public/([a-f0-9]{48}|default)/(query|reveal|viewed|confirm)$');
  if is_employee then
    link:=split_part(p_path,'/',4);
    op:=case when p_method='GET' then 'info' else split_part(p_path,'/',5) end;
    action_name:=case when link='default' and op='query' then 'DISCOVER' else upper(op) end;
    if not allowed('jd:'||op||':'||coalesce(p_ip,''),case when op='query' then 120 else 240 end) then
      outcome:='RATE_LIMITED'; code:=429; answer:=jsonb_build_object('message','查询过于频繁，请稍后重试');
    else
      begin
        answer:=card_public(op,link,p_body);
      exception
        when sqlstate 'P4101' or sqlstate 'P4102' or sqlstate 'P4103' or raise_exception then
          outcome:=case sqlstate when 'P4101' then 'UNAVAILABLE' when 'P4102' then 'INCOMPLETE'
            when 'P4103' then 'NO_MATCH' else 'ERROR' end;
          code:=409;answer:=jsonb_build_object('message',sqlerrm);
        when others then
          code:=500;outcome:='ERROR';answer:=jsonb_build_object('message','查询暂不可用，请稍后重试');
      end;
    end if;
    if op<>'info' then
      select * into b from card_batches where token=link;
      if code=200 and b.id is not null then
        if op='query' then
          select array_agg((v->>'id')::bigint) into ids from jsonb_array_elements(answer->'cards') v;
        else ids:=array[(p_body->>'cardId')::bigint]; end if;
        select coalesce(jsonb_agg(jsonb_build_object('card_id',t.id,'card_last4',t.card_last4,
          'batch_id',b.id,'batch_name',b.name) order by t.id),'[]') into refs
        from cards t where t.batch_id=b.id and t.id=any(ids);
      end if;
      insert into card_query_logs(source_ip,employee_name,employee_no,batch_id,batch_name,
        action,result,http_status,result_message,card_refs)
      values(left(coalesce(nullif(btrim(p_ip),''),'unknown'),128),left(coalesce(btrim(p_body->>'employeeName'),''),100),
        left(coalesce(btrim(p_body->>'employeeNo'),''),80),b.id,coalesce(b.name,case when link='default' then '查找批次' else '无效批次' end),
        action_name,outcome,code,case when code=200 then '操作成功' else left(answer->>'message',300) end,refs);
    end if;
    return jsonb_build_object('status',code,'body',answer);
  end if;
  if p_method='GET' and p_path='/cards/query-logs' then
    return award_cloud.prize_cloud_dispatch(p_method,p_path,p_body,p_session,p_ip);
  end if;
  if not allowed('jd:manage:'||coalesce(p_ip,''),180) then
    return jsonb_build_object('status',429,'body',jsonb_build_object('message','请求过于频繁，请稍后重试'));
  end if;
  select us.* into actor from users us join sessions s on s.user_id=us.id
    where s.token_hash=encode(digest(p_session,'sha256'),'hex') and s.expires_at>now() and s.version=us.token_version;
  if not found then return jsonb_build_object('status',401,'body',jsonb_build_object('message','请重新登录')); end if;
  if actor.role not in ('SUPER_ADMIN','ADMIN') then
    return jsonb_build_object('status',403,'body',jsonb_build_object('message','仅管理员可管理京东卡'));
  end if;
  begin
    answer:=card_admin(p_method,p_path,p_body,actor.id);
  exception
    when raise_exception then code:=409;answer:=jsonb_build_object('message',sqlerrm);
    when unique_violation then code:=409;answer:=jsonb_build_object('message','卡号、卡密或批次重复，整笔操作已取消');
    when invalid_text_representation or check_violation or not_null_violation or invalid_parameter_value
      or numeric_value_out_of_range or invalid_datetime_format or datetime_field_overflow then
      code:=400;answer:=jsonb_build_object('message','请核对京东卡资料、时间和字段格式');
    when lock_not_available or deadlock_detected then
      code:=409;answer:=jsonb_build_object('message','其他管理员正在操作，请刷新后重试');
  end;
  return jsonb_build_object('status',code,'body',answer);
end $$;

revoke all on function public.prize_cloud_api(text,text,jsonb,text,text) from public,anon,authenticated;
grant execute on function public.prize_cloud_api(text,text,jsonb,text,text) to service_role;
revoke all on function
  award_cloud.card_suffix(text),award_cloud.card_tag(text,text,text),award_cloud.card_identity(text,text,text),
  award_cloud.card_phase(award_cloud.card_batches,timestamptz),award_cloud.card_state(award_cloud.cards),
  award_cloud.card_summary(award_cloud.cards),award_cloud.card_user_error(text,text),
  award_cloud.card_batch_name(text,bigint),award_cloud.card_import(jsonb,boolean),
  award_cloud.card_set_batch(bigint,jsonb),award_cloud.card_assign(bigint,bigint,jsonb,bigint),
  award_cloud.card_admin(text,text,jsonb,bigint),award_cloud.card_public(text,text,jsonb)
  from public,anon,authenticated;
grant execute on function
  award_cloud.card_suffix(text),award_cloud.card_tag(text,text,text),award_cloud.card_identity(text,text,text),
  award_cloud.card_phase(award_cloud.card_batches,timestamptz),award_cloud.card_state(award_cloud.cards),
  award_cloud.card_summary(award_cloud.cards),award_cloud.card_user_error(text,text),
  award_cloud.card_batch_name(text,bigint),award_cloud.card_import(jsonb,boolean),
  award_cloud.card_set_batch(bigint,jsonb),award_cloud.card_assign(bigint,bigint,jsonb,bigint),
  award_cloud.card_admin(text,text,jsonb,bigint),award_cloud.card_public(text,text,jsonb)
  to service_role;
