-- Keep the original encrypted card payload and the existing public APIs intact.
-- An encrypted, per-batch directory contains only the assignment hash and
-- [name, employee number]. Page requests never need to open card payloads.
set local lock_timeout='5s';
create table award_cloud.card_directory (
  batch_id bigint primary key references award_cloud.card_batches(id) on delete cascade,
  identities bytea not null
);
alter table award_cloud.card_directory enable row level security;
revoke all on award_cloud.card_directory from public,anon,authenticated,service_role;
grant select,insert,update on award_cloud.card_directory to service_role;
create policy directory_service on award_cloud.card_directory for all to service_role using (true) with check (true);
create index card_roster_order on award_cloud.cards(batch_id,employee_hash,id);

-- Seed one representative per identity for old batches. Do not rewrite any card.
do $backfill$
declare k text; bid bigint;
begin
  select value into strict k from award_cloud.settings where name='card_key';
  for bid in select id from award_cloud.card_batches loop
    with representative as (
      select distinct on (employee_hash) employee_hash,card_data
      from award_cloud.cards where batch_id=bid order by employee_hash,id
    ), decoded as materialized (
      select employee_hash,extensions.pgp_sym_decrypt(card_data,k)::jsonb j from representative
    )
    insert into award_cloud.card_directory(batch_id,identities)
      select bid,extensions.pgp_sym_encrypt(coalesce(jsonb_object_agg(employee_hash,
        jsonb_build_array(j->>'employeeName',j->>'employeeNo')),'{}')::text,k,'cipher-algo=aes256')
      from decoded;
  end loop;
end $backfill$;

create function award_cloud.card_roster_page(bid bigint,p jsonb,all_rows boolean) returns jsonb
language plpgsql stable security invoker set search_path=pg_catalog,award_cloud,extensions,pg_temp as $$
declare
  term text:=lower(btrim(coalesce(p->>'keyword','')));
  state text:=coalesce(p->>'status','');
  requested int:=coalesce((p->>'page')::int,1);
  page_size int:=coalesce((p->>'size')::int,20);
  names jsonb; answer jsonb;
begin
  if page_size not between 1 and 100 or requested<1 or state not in ('','UNQUERIED','QUERIED','VIEWED','CONFIRMED')
    then raise exception '请核对名单查询条件'; end if;
  select pgp_sym_decrypt(d.identities,s.value)::jsonb into names
    from card_directory d join settings s on s.name='card_key' where d.batch_id=bid;
  if names is null then raise exception '未找到本批次名单，请刷新'; end if;
  with identities as materialized (
    select key employee_hash,value->>0 nm,value->>1 num from jsonb_each(names)
  ), ranked as materialized (
    select c.id,c.employee_hash,c.card_last4,c.first_viewed_at queried_at,c.viewed_at,c.confirmed_at,
      c.secret_issued_at is not null locked,c.legacy,c.revision,card_state(c) status,
      min(c.id) over person first_id,count(*) over person cards,count(c.confirmed_at) over person confirmed,
      row_number() over (partition by c.employee_hash order by c.id) pos
    from cards c where c.batch_id=bid window person as (partition by c.employee_hash)
  ), totals as (
    select count(*) total,count(confirmed_at) confirmed,count(*) filter(where pos=1) people,
      count(*) filter(where pos=1 and confirmed=cards) complete,
      count(*) filter(where pos=1 and confirmed>0 and confirmed<cards) partial
    from ranked
  ), matches as materialized (
    select r.*,i.nm,i.num from ranked r join identities i using(employee_hash)
    where (state='' or r.status=state) and
      (term='' or position(term in lower(i.nm))>0 or position(term in lower(i.num))>0)
  ), counts as (
    select count(*) total,count(distinct employee_hash) people,
      least(requested,greatest(1,(count(*)+page_size-1)/page_size)) page from matches
  ), picked as (
    select * from matches order by num,case when not all_rows then first_id end,id
    limit case when not all_rows then page_size end
    offset case when all_rows then 0 else (select (page-1)*page_size from counts) end
  ), output as (
    select coalesce(jsonb_agg(jsonb_build_object('id',id,'employee_name',nm,'employee_no',num,
      'revision',revision,'locked',locked,'legacy',legacy,'card_last4',card_last4,'status',status,
      'queried_at',queried_at,'viewed_at',viewed_at,'confirmed_at',confirmed_at) ||
      case when all_rows then '{}'::jsonb else jsonb_build_object('position',pos,'person_total',cards,
        'person_confirmed',confirmed) end order by num,case when not all_rows then first_id end,id),'[]') items
    from picked
  )
  select case when all_rows then o.items else
    to_jsonb(c)||jsonb_build_object('summary',to_jsonb(t),'items',o.items) end into answer
    from totals t cross join counts c cross join output o
    where t.people=(select count(*) from identities) and
      not exists(select from ranked r where not exists(select from identities i where i.employee_hash=r.employee_hash));
  if answer is null then raise exception '分配信息不一致，请核对名单'; end if;
  return answer;
end $$;

-- Preserve the existing admin session, rate limit, batch locks, validation,
-- revision checks and audit trail. Update directory and assignment atomically.
alter function award_cloud.card_admin(text,text,jsonb,bigint) rename to card_admin_before_pages;
create function award_cloud.card_admin(m text,path text,p jsonb,actor bigint)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,award_cloud,extensions,pg_temp as $$
declare bid bigint; cid bigint; k text; names jsonb; answer jsonb; target cards;
begin
  if m='POST' and path ~ '^/cards/batches/[0-9]+/records/page$' then
    return card_roster_page(split_part(path,'/',4)::bigint,p,false);
  elsif m='GET' and path ~ '^/cards/batches/[0-9]+/records$' then
    return card_roster_page(split_part(path,'/',4)::bigint,'{}',true);
  elsif m='POST' and path ~ '^/cards/batches/[0-9]+/records/eligible$' then
    bid:=split_part(path,'/',4)::bigint;
    cid:=(p->>'id')::bigint;
    perform 1 from card_batches where id=bid for share;
    select * into target from cards where batch_id=bid and id=cid;
    if not found or target.secret_issued_at is not null or target.revision::text is distinct from (p->>'revision')
      then raise exception '卡片已锁定或分配有变动，请刷新名单'; end if;
    return (select jsonb_agg(jsonb_build_object('id',id,'revision',revision,'card_last4',card_last4) order by id)
      from cards where batch_id=bid and employee_hash=target.employee_hash and secret_issued_at is null);
  end if;
  answer:=card_admin_before_pages(m,path,p,actor);
  if m='POST' and path='/cards/batches' then
    bid:=(answer->>'id')::bigint;
    select value into strict k from settings where name='card_key';
    select jsonb_object_agg(card_identity(k,nm,num),jsonb_build_array(nm,num)) into names
      from (select distinct btrim(r->>'employeeName') nm,btrim(r->>'employeeNo') num
        from jsonb_array_elements(p->'rows') r) x;
    insert into card_directory(batch_id,identities) values(bid,pgp_sym_encrypt(names::text,k,'cipher-algo=aes256'));
  elsif m='PATCH' and path ~ '^/cards/batches/[0-9]+/records/[0-9]+$' then
    bid:=split_part(path,'/',4)::bigint;
    select value into strict k from settings where name='card_key';
    select pgp_sym_decrypt(identities,k)::jsonb into strict names from card_directory where batch_id=bid for update;
    names:=names||jsonb_build_object(card_identity(k,btrim(p->>'employeeName'),btrim(p->>'employeeNo')),
      jsonb_build_array(btrim(p->>'employeeName'),btrim(p->>'employeeNo')));
    select jsonb_object_agg(d.key,d.value) into names from jsonb_each(names) d
      where exists(select from cards c where c.batch_id=bid and c.employee_hash=d.key);
    update card_directory set identities=pgp_sym_encrypt(names::text,k,'cipher-algo=aes256') where batch_id=bid;
  end if;
  return answer;
end $$;
revoke all on function award_cloud.card_admin(text,text,jsonb,bigint),award_cloud.card_roster_page(bigint,jsonb,boolean)
  from public,anon,authenticated;
grant execute on function award_cloud.card_admin(text,text,jsonb,bigint),award_cloud.card_roster_page(bigint,jsonb,boolean)
  to service_role;

-- Count once, clamp the page in the same snapshot, then project only masked
-- contact data for the selected rows. Preserve the existing 30-row default.
create index mail_batch_order on inventory.mail_members(batch_id,id);
create or replace function inventory.mail_roster(bid bigint,p jsonb)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  term text:=lower(left(btrim(coalesce(p->>'keyword','')),100));
  state text:=coalesce(p->>'status','');
  page_no int:=inventory.whole(coalesce(p->>'page','1'),1,1000000);
  page_size int:=inventory.whole(coalesce(p->>'size','30'),1,100);
begin
  return (
    with candidates as materialized (
      select id,submitted_at is not null registered,
        (state='' or (state='WAITING' and submitted_at is null) or (state='REGISTERED' and submitted_at is not null))
        and (term='' or position(term in lower(concat_ws(' ',employee_name,employee_no,department)))>0) matched
      from inventory.mail_members where batch_id=bid
    ), stats as (
      select count(*) "count",count(*) filter(where registered) registered,
        count(*) filter(where matched) total,
        least(page_no,greatest(1,(count(*) filter(where matched)+page_size-1)/page_size)) page
      from candidates
    ), picked as (
      select id from candidates where matched order by id
      limit page_size offset (select (page-1)*page_size from stats)
    ), details as (
      select m.id,m.employee_name,m.employee_no,m.department,m.revision,m.submitted_at,
        case when m.phone is not null then left(m.phone,3)||'****'||right(m.phone,4) end masked_phone
      from picked f join inventory.mail_members m on m.id=f.id where m.batch_id=bid
    )
    select to_jsonb(s)||jsonb_build_object('items',coalesce((select jsonb_agg(d order by id) from details d),'[]'))
    from stats s
  );
end $$;
