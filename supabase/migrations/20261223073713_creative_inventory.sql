-- Extend the existing award_cloud service. The previous tables, sessions, and
-- card audit RPC stay in place. This deployment starts with an empty physical ledger.
set local lock_timeout = '5s';
lock table award_cloud.activities, award_cloud.records, award_cloud.stocks in share row exclusive mode;
do $guard$
begin
  if exists(select 1 from award_cloud.records) or exists(select 1 from award_cloud.stocks) then
    raise exception '发现已有实物记录，请先核对期初库存和历史预留，未执行升级';
  end if;
end $guard$;

create schema inventory;
revoke all on schema inventory from public, anon, authenticated;
grant usage on schema inventory to service_role;

create table inventory.items (
  id bigint generated always as identity primary key,
  sku text not null unique check (sku ~ '^[A-Z0-9][A-Z0-9._-]{0,39}$'),
  name text not null check (name = btrim(name) and length(name) between 1 and 100),
  category text not null default '' check (length(category) <= 50),
  unit text not null default '件' check (length(unit) between 1 and 12),
  location text not null default '' check (length(location) <= 100),
  note text not null default '' check (length(note) <= 500),
  for_prize boolean not null default false,
  active boolean not null default true,
  threshold integer not null default 0 check (threshold between 0 and 100000000),
  on_hand integer not null default 0 check (on_hand between 0 and 1000000000),
  reserved integer not null default 0 check (reserved between 0 and on_hand),
  available integer generated always as (on_hand - reserved) stored,
  revision integer not null default 1,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (active or on_hand=0),
  check (for_prize or reserved=0)
);
-- Legacy winner spreadsheets use the item name. Reject ambiguous matches.
create unique index items_unique_name on inventory.items (lower(name));
create index items_category on inventory.items (category, id);
alter table award_cloud.records add column item_id bigint not null references inventory.items(id);
alter table award_cloud.records add column claim_revision integer not null default 1;
create index records_item_status on award_cloud.records(item_id,status);
create index waiting_in_activity on award_cloud.records(activity_id,item_id) where status='WAITING';
alter table award_cloud.batches add column invalidated boolean not null default false;

create table inventory.movements (
  id bigint generated always as identity primary key,
  item_id bigint not null references inventory.items(id),
  sku text not null,
  item_name text not null,
  unit text not null,
  kind text not null check (kind in (
    'OPENING','PURCHASE','RETURN','OTHER_IN','USE','GIFT','SALE','DAMAGE','OTHER_OUT',
    'COUNT','RESERVE','RELEASE','CLAIM','REVERSE'
  )),
  delta integer not null,
  reserved_delta integer not null,
  balance integer not null check (balance >= 0),
  held integer not null check (held between 0 and balance),
  party text not null default '' check (length(party)<=120),
  note text not null default '' check (length(note)<=500),
  actor_id bigint,
  actor text not null,
  activity_id bigint,
  activity_name text,
  record_id bigint,
  reverses bigint unique references inventory.movements(id),
  created_at timestamptz not null default clock_timestamp(),
  check ((kind='REVERSE') = (reverses is not null)),
  check (case
    when kind='CLAIM' then record_id is not null and delta<0 and reserved_delta=delta
    when kind='RESERVE' then delta=0 and reserved_delta>0 and activity_id is not null
    when kind='RELEASE' then delta=0 and reserved_delta<0 and activity_id is not null
    when kind in ('OPENING','PURCHASE','RETURN','OTHER_IN') then delta>0 and reserved_delta=0
    when kind in ('USE','GIFT','SALE','DAMAGE','OTHER_OUT') then delta<0 and reserved_delta=0
    else reserved_delta=0 end)
);
create unique index single_issue_per_record on inventory.movements(record_id) where kind='CLAIM';
create index movements_by_item on inventory.movements(item_id,id desc);
create index movements_by_activity on inventory.movements(activity_id,id desc) where activity_id is not null;
create index movements_by_time on inventory.movements(created_at desc);
create index movements_by_kind on inventory.movements(kind,id desc);
create table inventory.requests (
  actor_id bigint not null,
  request_id uuid not null,
  fingerprint text not null,
  result jsonb,
  created_at timestamptz not null default now(),
  primary key (actor_id,request_id)
);
create table inventory.item_changes (
  id bigint generated always as identity primary key,
  item_id bigint not null references inventory.items(id),
  actor_id bigint not null,
  actor text not null,
  changes jsonb not null,
  created_at timestamptz not null default now()
);
create index changes_by_item on inventory.item_changes(item_id,id desc);
alter table inventory.items enable row level security;
alter table inventory.movements enable row level security;
alter table inventory.requests enable row level security;
alter table inventory.item_changes enable row level security;
revoke all on all tables in schema inventory from public,anon,authenticated;
revoke all on all sequences in schema inventory from public,anon,authenticated;
grant select,insert,update on inventory.items, inventory.requests to service_role;
grant select,insert on inventory.movements,inventory.item_changes to service_role;
grant usage,select on all sequences in schema inventory to service_role;

create function inventory.whole(v text, min_value integer default 0, max_value integer default 100000000)
returns integer language plpgsql immutable set search_path=pg_catalog,pg_temp as $$
begin
  if v is null or v !~ '^[0-9]{1,10}$' or v::bigint not between min_value and max_value then
    raise exception '数量必须是 % 到 % 之间的整数',min_value,max_value;
  end if;
  return v::integer;
end $$;

-- One lock and one append-only entry per change. Neither callers nor clients supply balances.
create function inventory.post(
  p_item bigint, p_kind text, p_delta int, p_held int default 0,
  p_party text default '', p_note text default '', p_activity bigint default null,
  p_record bigint default null, p_reverse bigint default null
) returns bigint language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  i inventory.items; movement_id bigint; event_name text;
begin
  select * into i from inventory.items where id=p_item for no key update;
  if not found or not i.active then raise exception '物品不存在或已停用'; end if;
  if p_kind in ('RESERVE','CLAIM') and not i.for_prize then
    raise exception '“%”未设为可用奖品', i.name;
  end if;
  if i.reserved+p_held < 0 then raise exception '“%”的预留数量异常，请核对中奖名单',i.name; end if;
  if i.on_hand::bigint+p_delta < i.reserved+p_held then
    raise exception '“%”可用 % %，已预留 % %，库存不足，整笔操作已取消',
      i.name,i.available,i.unit,i.reserved,i.unit;
  end if;
  if i.on_hand::bigint+p_delta>1000000000 then raise exception '库存超出上限'; end if;
  if p_activity is not null then select name into event_name from award_cloud.activities where id=p_activity; end if;
  update inventory.items set on_hand=on_hand+p_delta,reserved=reserved+p_held,
    revision=revision+1,updated_at=clock_timestamp() where id=p_item returning * into i;
  insert into inventory.movements(item_id,sku,item_name,unit,kind,delta,reserved_delta,balance,held,
      party,note,actor_id,actor,activity_id,activity_name,record_id,reverses)
  values(i.id,i.sku,i.name,i.unit,p_kind,p_delta,p_held,i.on_hand,i.reserved,p_party,p_note,
    nullif(current_setting('inventory.actor_id',true),'')::bigint,
    coalesce(nullif(current_setting('inventory.actor',true),''),'员工自领取'),
    p_activity,event_name,p_record,p_reverse)
  returning id into movement_id;
  return movement_id;
end $$;

create function inventory.put_item(p_body jsonb, p_id bigint default null)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,extensions,pg_temp as $$
declare
  i inventory.items; before_item jsonb;
  v_name text := btrim(p_body->>'name');
  v_sku text := upper(btrim(coalesce(p_body->>'sku','')));
  v_unit text := coalesce(nullif(btrim(p_body->>'unit'),''),'件');
  v_category text := btrim(coalesce(p_body->>'category',''));
  v_location text := btrim(coalesce(p_body->>'location',''));
  v_note text := btrim(coalesce(p_body->>'note',''));
  v_threshold int := inventory.whole(coalesce(p_body->>'threshold','0'));
  v_opening int := inventory.whole(coalesce(p_body->>'opening','0'));
  v_prize boolean := coalesce((p_body->>'for_prize')::boolean,false);
  v_active boolean := coalesce((p_body->>'active')::boolean,true);
begin
  if coalesce(v_name,'')='' or length(v_name)>100 or v_name ~ '[[:cntrl:]]' then raise exception '请填写 1 到 100 字的物品名称'; end if;
  if v_sku='' and p_id is null then v_sku:='WC-'||upper(encode(gen_random_bytes(5),'hex')); end if;
  if v_sku !~ '^[A-Z0-9][A-Z0-9._-]{0,39}$' then raise exception '编码请使用字母或数字开头，可包含点、短横线和下划线，最多 40 位'; end if;
  if p_id is null then
    insert into inventory.items(sku,name,category,unit,location,note,for_prize,threshold)
    values(v_sku,v_name,v_category,v_unit,v_location,v_note,v_prize,v_threshold) returning * into i;
  else
    select * into i from inventory.items where id=p_id for no key update;
    if not found then raise exception '物品不存在'; end if;
    if (p_body->>'revision')::int is distinct from i.revision then raise exception '物品已发生变动，请刷新后重试'; end if;
    if v_opening<>0 or i.sku<>v_sku then raise exception '不能修改物品编码或重复设置期初数量'; end if;
    if not v_active and i.on_hand>0 then raise exception '请先处理剩余库存再停用'; end if;
    if not v_prize and i.reserved>0 then raise exception '请先释放活动预留再关闭奖品用途'; end if;
    if v_name<>i.name and exists(select from award_cloud.records where item_id=p_id) then
      raise exception '物品已关联中奖名单，请保留原名称';
    end if;
    if i.unit<>v_unit and exists(select from inventory.movements where item_id=p_id) then
      raise exception '已有流水的物品不能更改计量单位';
    end if;
    before_item:=to_jsonb(i);
    update inventory.items set name=v_name,category=v_category,unit=v_unit,location=v_location,note=v_note,
      for_prize=v_prize,active=v_active,threshold=v_threshold,revision=revision+1,updated_at=clock_timestamp()
      where id=p_id returning * into i;
  end if;
  insert into inventory.item_changes(item_id,actor_id,actor,changes)
    values(i.id,current_setting('inventory.actor_id')::bigint,current_setting('inventory.actor'),
      jsonb_build_object('before',before_item,'after',to_jsonb(i)));
  if v_opening>0 then
    perform inventory.post(i.id,'OPENING',v_opening,0,'','建档期初');
    select * into i from inventory.items where id=i.id;
  end if;
  return to_jsonb(i);
end $$;

create function inventory.write_movement(p_body jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  i inventory.items; prev inventory.movements; movement_id bigint;
  k text := p_body->>'kind'; v_item bigint := (p_body->>'itemId')::bigint;
  q int; party text := btrim(coalesce(p_body->>'party',''));
  note text := btrim(coalesce(p_body->>'note',''));
begin
  if k='REVERSE' then
    select * into prev from inventory.movements where id=(p_body->>'movementId')::bigint;
    if not found or prev.kind in ('CLAIM','RESERVE','RELEASE','REVERSE') or prev.delta=0 then
      raise exception '该流水不支持冲正';
    end if;
    if note='' then raise exception '请填写冲正原因'; end if;
    v_item:=prev.item_id;
  end if;
  select * into i from inventory.items where id=v_item for no key update;
  if not found or not i.active then raise exception '物品不存在或已停用'; end if;
  if k='REVERSE' then
    if exists(select from inventory.movements where reverses=prev.id) then raise exception '该流水已经冲正'; end if;
    q:=-prev.delta; party:=prev.party;
  elsif k='COUNT' then
    if (p_body->>'revision')::int is distinct from i.revision then raise exception '库存已经变化，请刷新后重新盘点'; end if;
    q:=inventory.whole(p_body->>'quantity',0,1000000000)-i.on_hand;
    if note='' then raise exception '请填写盘点说明'; end if;
  elsif k in ('PURCHASE','RETURN','OTHER_IN','USE','GIFT','SALE','DAMAGE','OTHER_OUT') then
    if p_body ? 'revision' and (p_body->>'revision')::int is distinct from i.revision then
      raise exception '库存已有变动，请刷新后重新核对数量';
    end if;
    q:=inventory.whole(p_body->>'quantity',1);
    if k in ('USE','GIFT','SALE','DAMAGE','OTHER_OUT') then q:=-q; end if;
    if party='' and note='' then raise exception '请填写来源、去向或备注'; end if;
  else raise exception '不支持该出入库类型';
  end if;
  movement_id:=inventory.post(v_item,k,q,0,party,note,null,null,prev.id);
  return (select to_jsonb(m) from inventory.movements m where m.id=movement_id);
end $$;

create function inventory.change(principal bigint, p_path text, p_body jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,extensions,pg_temp as $$
declare
  key uuid:=(p_body->>'requestId')::uuid;
  fingerprint_value text:=encode(digest(p_path||p_body::text,'sha256'),'hex');
  previous inventory.requests; answer jsonb; row_value jsonb; n int:=0;
begin
  if key is null then raise exception '缺少业务单号，请刷新后重试'; end if;
  insert into inventory.requests(actor_id,request_id,fingerprint)
    values(principal,key,fingerprint_value) on conflict do nothing;
  if not found then
    select * into previous from inventory.requests where actor_id=principal and request_id=key;
    if previous.fingerprint<>fingerprint_value then raise exception '重复单号对应不同内容，请刷新'; end if;
    return previous.result;
  end if;
  if p_path='/inventory/items' then answer:=inventory.put_item(p_body);
  elsif p_path ~ '^/inventory/items/[0-9]+$' then answer:=inventory.put_item(p_body,split_part(p_path,'/',4)::bigint);
  elsif p_path='/inventory/import' then
    if jsonb_typeof(p_body->'rows') is distinct from 'array' or jsonb_array_length(p_body->'rows') not between 1 and 1000 then
      raise exception '一次可创建 1 到 1000 个物品';
    end if;
    for row_value in select value from jsonb_array_elements(p_body->'rows') loop
      n:=n+1;
      begin
        perform inventory.put_item(row_value);
      exception
        when unique_violation then raise exception '第 % 行编码或名称重复，整批未导入',n+1;
        when raise_exception then raise exception '第 % 行 %，整批未导入',n+1,sqlerrm;
      end;
    end loop;
    answer:=jsonb_build_object('imported',n);
  elsif p_path='/inventory/movements' then answer:=inventory.write_movement(p_body);
  else raise exception '不支持此操作';
  end if;
  update inventory.requests set result=answer where actor_id=principal and request_id=key;
  return answer;
end $$;

create function inventory.read_ledger(p_body jsonb)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  v_item bigint:=nullif(p_body->>'itemId','')::bigint;
  v_kind text:=nullif(p_body->>'kind','');
  keyword text:=lower(left(btrim(coalesce(p_body->>'keyword','')),100));
  from_date timestamptz:=nullif(p_body->>'from','')::date::timestamp at time zone 'Asia/Shanghai';
  to_date timestamptz:=(nullif(p_body->>'to','')::date+1)::timestamp at time zone 'Asia/Shanghai';
  page_no int:=inventory.whole(coalesce(p_body->>'page','1'),1,1000000);
  page_size int:=inventory.whole(coalesce(p_body->>'size','30'),1,1000);
  high bigint:=coalesce((p_body->>'high')::bigint,(select coalesce(max(id),0) from inventory.movements));
begin
  return (
    with filtered as materialized (
      select m.id from inventory.movements m
      where m.id<=high and (v_item is null or m.item_id=v_item)
      and (v_kind is null or m.kind=v_kind or (v_kind='IN' and m.delta>0)
        or (v_kind='OUT' and m.delta<0) or (v_kind='HOLD' and m.kind in ('RESERVE','RELEASE')))
      and (from_date is null or m.created_at>=from_date) and (to_date is null or m.created_at<to_date)
      and (keyword='' or position(keyword in lower(concat_ws(' ',m.sku,m.item_name,m.party,m.note,m.actor,m.activity_name,m.id)))>0)
    ), page as (
      select m.*,r.id reversed_by from (select id from filtered order by id desc limit page_size offset (page_no-1)*page_size) f
      join inventory.movements m on m.id=f.id left join inventory.movements r on r.reverses=m.id and r.id<=high
    )
    select jsonb_build_object('total',(select count(*) from filtered),'high',high,
      'items',coalesce(jsonb_agg(to_jsonb(page) order by page.id desc),'[]')) from page
  );
end $$;

create function inventory.overview()
returns jsonb language sql stable security invoker set search_path=pg_catalog,inventory,pg_temp as $$
  with daily as (
    select (created_at at time zone 'Asia/Shanghai')::date d,
      sum(greatest(delta,0)) as inbound,sum(greatest(-delta,0)) as outbound,
      count(*) filter(where delta<>0) as entries
    from inventory.movements
    where created_at>=(((now() at time zone 'Asia/Shanghai')::date-6)::timestamp at time zone 'Asia/Shanghai')
    group by 1
  ), chart as (
    select t.d,coalesce(daily.inbound,0) as inbound,coalesce(daily.outbound,0) as outbound,coalesce(daily.entries,0) as entries
    from (select (now() at time zone 'Asia/Shanghai')::date-x as d from generate_series(0,6) x) t
    left join daily using(d)
  )
  select jsonb_build_object(
    'items', (select coalesce(jsonb_agg(to_jsonb(i) order by i.active desc,i.id desc),'[]') from inventory.items i),
    'recent', (select coalesce(jsonb_agg(m order by m.id desc),'[]') from (select * from inventory.movements order by id desc limit 6) m),
    'trend', (select jsonb_agg(chart order by d) from chart),
    'events',(select count(*) from award_cloud.activities where status='ACTIVE'),
    'waiting',(select count(*) from award_cloud.records r join award_cloud.activities a on a.id=r.activity_id
       where r.status='WAITING' and a.status<>'ENDED'),
    'cards',(select jsonb_build_object('total',count(*),'viewed',count(first_viewed_at)) from award_cloud.cards)
  )
$$;

create function inventory.item_detail(p_id bigint)
returns jsonb language sql stable security invoker set search_path=pg_catalog,inventory,pg_temp as $$
  select jsonb_build_object('item',(select to_jsonb(i) from inventory.items i where i.id=p_id),
    'holds',coalesce((select jsonb_agg(s order by s.id desc) from (
      select a.id,a.name,a.status,sum(r.quantity) quantity from award_cloud.records r
      join award_cloud.activities a on a.id=r.activity_id
      where r.item_id=p_id and r.status='WAITING' and a.status<>'ENDED' group by a.id
    ) s),'[]'),
    'changes',coalesce((select jsonb_agg(c order by c.id desc) from (
      select id,actor,created_at,changes from inventory.item_changes where item_id=p_id order by id desc limit 30
    ) c),'[]'))
$$;

-- Prize allocation follows the actual winner list. No prize operation creates physical stock.
-- Activities are locked before records and items. Every multi-item operation orders by item id.
create function inventory.bind_item()
returns trigger language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare i inventory.items;
begin
  select * into i from inventory.items where lower(name)=lower(btrim(new.prize_name));
  if not found then raise exception '未找到物品“%”，请先建档并入库',left(new.prize_name,100); end if;
  if not i.active or not i.for_prize then raise exception '物品“%”已停用或未设为可用奖品',i.name; end if;
  new.prize_name:=i.name;
  new.item_id:=i.id;
  return new;
end $$;
create trigger bind_item before insert or update of prize_name on award_cloud.records
for each row execute function inventory.bind_item();

create function inventory.check_activity()
returns trigger language plpgsql security invoker set search_path=pg_catalog,pg_temp as $$
begin
  if new.start_time is not null and new.end_time is not null and new.start_time::timestamp>new.end_time::timestamp then
    raise exception '开始时间不能晚于结束时间';
  end if;
  if length(new.description)>2000 then raise exception '活动描述不能超过 2000 字'; end if;
  return new;
end $$;
create trigger check_activity before insert or update on award_cloud.activities
for each row execute function inventory.check_activity();

-- The difference between allocations before and after a list change is the reservation change.
-- On closure we release all waiting units. Reopening rechecks availability atomically.
create function inventory.sync_event(p_id bigint, old_status text, new_status text)
returns void language plpgsql security invoker set search_path=pg_catalog,inventory,award_cloud,pg_temp as $$
declare line record; change int;
begin
  for line in
    with wanted as (
      select r.item_id,min(r.prize_name) as prize_name,sum(r.quantity)::int as total,
        coalesce(sum(r.quantity) filter(where r.status='CLAIMED'),0)::int as issued,
        coalesce(sum(r.quantity) filter(where r.status='WAITING'),0)::int as waiting
      from award_cloud.records r where r.activity_id=p_id group by r.item_id
    ), original as (
      select i.id as item_id,s.remaining_quantity from award_cloud.stocks s
      join inventory.items i on i.name=s.prize_name where s.activity_id=p_id
    )
    select i.id,i.name,i.active,i.for_prize,w.prize_name,w.total,w.issued,w.waiting,o.remaining_quantity
    from inventory.items i left join wanted w on i.id=w.item_id left join original o on i.id=o.item_id
    where w.item_id is not null or o.item_id is not null order by i.id for no key update of i
  loop
    if line.total is not null and line.name<>line.prize_name then
      raise exception '物品名称已变动，请刷新后重试';
    end if;
    change:=(case when new_status='ENDED' then 0 else coalesce(line.waiting,0) end)
      -(case when old_status='ENDED' then 0 else coalesce(line.remaining_quantity,0) end);
    if change<>0 then
      perform inventory.post(line.id,case when change>0 then 'RESERVE' else 'RELEASE' end,0,change,'',
        case when new_status='ENDED' then '活动结束' when old_status='ENDED' then '重新预留' else '中奖名单调整' end,p_id);
    end if;
    if line.total is null then
      delete from award_cloud.stocks where activity_id=p_id and prize_name=line.name;
    else
      insert into award_cloud.stocks(activity_id,prize_name,total_quantity,claimed_quantity,remaining_quantity)
        values(p_id,line.name,line.total,line.issued,line.waiting)
        on conflict(activity_id,prize_name) do update set total_quantity=excluded.total_quantity,
          claimed_quantity=excluded.claimed_quantity,remaining_quantity=excluded.remaining_quantity;
    end if;
  end loop;
end $$;

create function inventory.edit_winners(p_id bigint,p_method text,p_body jsonb,p_record bigint,p_import boolean)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,award_cloud,extensions,pg_temp as $$
declare
  a award_cloud.activities; r award_cloud.records; entries jsonb; bad record; amount int;
begin
  select * into a from award_cloud.activities where id=p_id for update;
  if not found then raise exception '活动不存在'; end if;
  if a.status='ENDED' then raise exception '已结束的活动不可修改名单，请先重新开启'; end if;
  if p_record is not null then
    select * into r from award_cloud.records where id=p_record and activity_id=p_id for update;
    if not found or r.status<>'WAITING' then raise exception '记录不存在或已经领取'; end if;
    if p_method='PUT' and p_body ? 'revision' and (p_body->>'revision')::int is distinct from r.claim_revision then
      raise exception '中奖记录已变动，请刷新后再修改';
    end if;
    -- Invalidate previously generated QR batches, including cross-event batches.
    update award_cloud.batches b set invalidated=true where b.status='WAITING' and not b.invalidated
      and exists (select from award_cloud.batch_items bi where bi.batch_id=b.id and bi.record_id=p_record);
  end if;
  if p_method='DELETE' then
    delete from award_cloud.records where id=p_record and activity_id=p_id;
  else
    entries:=case when p_import then p_body->'rows' else jsonb_build_array(p_body) end;
    if jsonb_typeof(entries) is distinct from 'array' or jsonb_array_length(entries) not between 1 and 10000 then
      raise exception '请填写 1 到 10000 条记录';
    end if;
    select idx,entry into bad from jsonb_array_elements(entries) with ordinality x(entry,idx)
    where coalesce(length(btrim(entry->>'employeeName')),0) not between 1 and 100
      or coalesce(length(btrim(entry->>'employeeNo')),0) not between 1 and 80
      or coalesce(length(btrim(entry->>'prizeName')),0) not between 1 and 100
      or length(coalesce(entry->>'department',''))>120
      or coalesce(entry->>'quantity','') !~ '^[1-9][0-9]{0,7}$' limit 1;
    if found then raise exception '第 % 条记录的姓名、工号、奖品或正整数数量不正确',bad.idx; end if;
    if p_record is null then
      insert into award_cloud.records(activity_id,employee_name,employee_no,department,prize_name,quantity)
        select p_id,btrim(x->>'employeeName'),btrim(x->>'employeeNo'),btrim(coalesce(x->>'department','')),
          btrim(x->>'prizeName'),(x->>'quantity')::int from jsonb_array_elements(entries) x;
      get diagnostics amount = row_count;
    else
      update award_cloud.records set employee_name=btrim(p_body->>'employeeName'),employee_no=btrim(p_body->>'employeeNo'),
        department=btrim(coalesce(p_body->>'department','')),prize_name=btrim(p_body->>'prizeName'),
        quantity=(p_body->>'quantity')::int,claim_token=encode(gen_random_bytes(24),'hex'),claim_revision=claim_revision+1
      where id=p_record;
    end if;
  end if;
  perform inventory.sync_event(p_id,a.status,a.status);
  return jsonb_build_object('imported',coalesce(amount,0),'id',p_record);
end $$;

-- Legacy gift packs only bring activity history and pending demand.
-- A packing list is never an opening balance or permission to deduct again.
create function inventory.import_event(pack jsonb)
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
  for batch_data in select value from jsonb_array_elements(coalesce(pack->'batches','[]')) loop
    if batch_data->>'status'='COMPLETED' then
      insert into award_cloud.batches(activity_id,receiver_name,receiver_employee_no,claim_mode,status,created_at,completed_at)
        values(a.id,batch_data->>'receiver_name',batch_data->>'receiver_employee_no',batch_data->>'claim_mode',
        'COMPLETED',(batch_data->>'created_at')::timestamptz,(batch_data->>'completed_at')::timestamptz) returning id into new_batch;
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
  if p_batch is not null and exists(select from award_cloud.records r join award_cloud.activities a on a.id=r.activity_id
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

create function inventory.public_rows(p_name text,p_no text,p_activity bigint,p_proxy boolean)
returns jsonb language sql stable security invoker set search_path=pg_catalog,award_cloud,pg_temp as $$
  select coalesce(jsonb_agg(to_jsonb(s) order by s.activity_id,s.id),'[]')
  from (
    select r.id,r.claim_revision,r.activity_id,a.name as activity_name,a.claim_mode,r.prize_name,r.quantity,i.unit,r.status,
      case when not p_proxy and p_activity is not null and r.status='WAITING'
        and a.status='ACTIVE' and a.claim_mode='STAFF_VERIFY' then r.claim_token end as claim_token,
      r.claimed_time,l.claim_type,case when not p_proxy then l.actual_receiver end as actual_receiver
      from award_cloud.records r join award_cloud.activities a on a.id=r.activity_id
      join inventory.items i on i.id=r.item_id left join award_cloud.logs l on l.record_id=r.id
      where r.employee_name=p_name and r.employee_no=p_no
        and (p_activity is null or r.activity_id=p_activity)
        and (not p_proxy or a.allow_relaxed_proxy=1)
        and ((p_activity is not null and not p_proxy) or (r.status='WAITING' and a.status='ACTIVE'))
  ) s
$$;

create function inventory.public_action(p_path text,p jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,award_cloud,inventory,pg_temp as $$
declare
  a award_cloud.activities; b award_cloud.batches; person jsonb; entries jsonb; rowset jsonb;
  v_name text; v_no text; v_proxy_name text; v_proxy_no text; found_person boolean;
  is_global boolean:=p_path like '/public/global-%'; ids bigint[]; requested bigint[]; people jsonb:='[]';
  is_batch boolean:=p_path in ('/public/claim-batches','/public/global-claim-batches');
begin
  if not is_global then
    select * into a from award_cloud.activities where public_token=p->>'activityToken';
    if not found then raise exception '活动不存在'; end if;
  end if;
  if p_path in ('/public/query','/public/global-query') then
    v_name:=btrim(p->>'employeeName'); v_no:=btrim(p->>'employeeNo');
    if coalesce(v_name,'')='' or coalesce(v_no,'')='' then raise exception '请输入姓名和工号'; end if;
    select exists(select from award_cloud.records r where r.employee_name=v_name and r.employee_no=v_no
      and (is_global or r.activity_id=a.id)) into found_person;
    return jsonb_build_object('employeeName',v_name,'employeeNo',v_no,'employeeExists',found_person,
      'activity',case when not is_global then to_jsonb(a) end,'records',inventory.public_rows(v_name,v_no,a.id,false));
  end if;
  v_name:=btrim(p->>'receiverName'); v_no:=btrim(p->>'receiverEmployeeNo');
  if not exists(select from award_cloud.records where employee_name=v_name and employee_no=v_no and (is_global or activity_id=a.id)) then
    raise exception '请核对本人姓名和工号';
  end if;
  if not is_global and a.status<>'ACTIVE' then raise exception '活动尚未开始或已结束'; end if;
  entries:=case when p_path='/public/proxy-query' then jsonb_build_array(p)
    else coalesce(p->'proxyPeople',p->'people','[]') end;
  if jsonb_typeof(entries) is distinct from 'array' or jsonb_array_length(entries)>50
    or (not is_batch and jsonb_array_length(entries)=0) then raise exception '每次最多添加 50 位代领对象'; end if;
  if jsonb_array_length(entries)>0 and not is_global and a.allow_relaxed_proxy<>1 then raise exception '当前活动未开启代领'; end if;
  if is_batch then
    select array_agg(r.id order by r.id) into ids from award_cloud.records r join award_cloud.activities ac on ac.id=r.activity_id
      where r.employee_name=v_name and r.employee_no=v_no and r.status='WAITING' and ac.status='ACTIVE'
        and (is_global or r.activity_id=a.id);
  end if;
  for person in select value from jsonb_array_elements(entries) loop
    v_proxy_name:=btrim(person->>'employeeName'); v_proxy_no:=btrim(person->>'employeeNo');
    if (v_name=v_proxy_name and v_no=v_proxy_no) or exists(select from jsonb_array_elements(people) x
      where x->>'employeeName'=v_proxy_name and x->>'employeeNo'=v_proxy_no) then
      raise exception '本人或相同代领对象不可重复添加'; end if;
    rowset:=inventory.public_rows(v_proxy_name,v_proxy_no,a.id,true);
    if jsonb_array_length(rowset)=0 then raise exception '代领信息不匹配或没有可代领奖品'; end if;
    people:=people||jsonb_build_array(jsonb_build_object('employeeName',v_proxy_name,'employeeNo',v_proxy_no,'records',rowset));
    if is_batch then ids:=ids||array(select (x->>'id')::bigint from jsonb_array_elements(rowset) x); end if;
  end loop;
  if not is_batch then
    return case when p_path='/public/proxy-query' then people->0 else jsonb_build_object('people',people) end;
  end if;
  -- IDs alone are not proof of a proxy. Rebuild the authorized set from name and employee no.
  if coalesce(cardinality(ids),0) not between 1 and 1000 then raise exception '无待领取奖品或超过 1000 条'; end if;
  if p ? 'recordIds' then
    select array_agg(x::bigint) into requested from jsonb_array_elements_text(p->'recordIds') x;
    if requested is null or cardinality(requested)<>cardinality(ids) or not (requested @> ids and ids @> requested) then
      raise exception '领取清单已变更或未核对代领人，请重新查询'; end if;
  end if;
  perform id from award_cloud.activities where id in (select activity_id from award_cloud.records where id=any(ids)) order by id for update;
  perform id from award_cloud.records where id=any(ids) order by id for update;
  if p ? 'recordRevisions' and exists(select from award_cloud.records r where r.id=any(ids)
      and (p->'recordRevisions'->>(r.id::text))::int is distinct from r.claim_revision) then
    raise exception '奖品或数量已经变更，请重新查询确认';
  end if;
  if not is_global and p ? 'claimMode' and a.claim_mode is distinct from p->>'claimMode' then
    raise exception '活动领取方式已调整，请重新查询';
  end if;
  if (select count(*) from award_cloud.records r join award_cloud.activities ac on ac.id=r.activity_id
      where r.id=any(ids) and r.status='WAITING' and ac.status='ACTIVE'
      and (is_global or (ac.id=a.id and ac.claim_mode=a.claim_mode))
      and ((r.employee_name=v_name and r.employee_no=v_no) or (ac.allow_relaxed_proxy=1
        and exists(select from jsonb_array_elements(people) x where x->>'employeeName'=r.employee_name and x->>'employeeNo'=r.employee_no))))
    <>cardinality(ids) then raise exception '名单或活动已变化，请重新查询'; end if;
  insert into award_cloud.batches(activity_id,receiver_name,receiver_employee_no,claim_mode)
    values(a.id,v_name,v_no,case when is_global then 'STAFF_VERIFY' else a.claim_mode end) returning * into b;
  insert into award_cloud.batch_items(batch_id,record_id) select b.id,unnest(ids);
  if b.claim_mode='SELF_CLAIM' then perform award_cloud.finish(ids,v_name,v_no,'员工自领取','',b.id,true); end if;
  return jsonb_build_object('batchToken',b.batch_token,'claimMode',b.claim_mode);
end $$;
create function inventory.ticket(p_path text,p_method text,p jsonb,staff text)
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
    if b.status='WAITING' and exists(select from award_cloud.records rec join award_cloud.activities ac on ac.id=rec.activity_id
      where rec.id=any(ids) and (rec.status<>'WAITING' or ac.status<>'ACTIVE'
        or (b.activity_id is not null and ac.claim_mode<>b.claim_mode)
        or (ac.allow_relaxed_proxy<>1 and (rec.employee_no<>b.receiver_employee_no or rec.employee_name<>b.receiver_name)))) then
      raise exception '部分奖品已领取或活动有调整，请重新查询';
    end if;
    select jsonb_agg(jsonb_build_object('id',rec.id,'activity_name',ac.name,'employee_name',rec.employee_name,
      'employee_no',rec.employee_no,'prize_name',rec.prize_name,'quantity',rec.quantity,'unit',i.unit,'status',rec.status)
      order by rec.id) into response from award_cloud.records rec join award_cloud.activities ac on ac.id=rec.activity_id
      join inventory.items i on i.id=rec.item_id where rec.id=any(ids);
    return to_jsonb(b)||jsonb_build_object('records',response,'activity_name',coalesce((select name from award_cloud.activities where id=b.activity_id),'跨活动领奖'),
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

-- Keep the previous login, users, card encryption and query audit implementations.
-- Only exact, vetted paths delegate to the previous dispatcher. The public RPC
-- is still restricted to service_role and the existing edge function.
alter function award_cloud.prize_cloud_dispatch(text,text,jsonb,text,text) rename to prize_v2_dispatch;
create function award_cloud.prize_cloud_dispatch(p_method text,p_path text,p_body jsonb default '{}',p_session text default '',p_ip text default '')
returns jsonb language plpgsql security invoker set search_path=pg_catalog,award_cloud,extensions,pg_temp as $$
declare
  u award_cloud.users; answer jsonb; event_id bigint; a award_cloud.activities;
  is_ticket boolean; is_public boolean; response jsonb;
begin
  if p_path='/health' and p_method='GET' then
    return jsonb_build_object('status',200,'body',jsonb_build_object('ok',true,'version','3.0.0-inventory'));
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
    elsif p_method='POST' and p_path='/activities/package-import' then
      answer:=inventory.import_event(p_body->'package');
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
    elsif p_method='GET' and p_path ~ '^/activities/[0-9]+/stocks$' then
      event_id:=split_part(p_path,'/',3)::bigint;
      select coalesce(jsonb_agg(to_jsonb(s)||jsonb_build_object('sku',i.sku,'unit',i.unit,'on_hand',i.on_hand,
        'available',i.available,'reserved_here',case when ac.status='ENDED' then 0 else s.remaining_quantity end)
        order by s.id),'[]') into answer from award_cloud.stocks s join inventory.items i on i.name=s.prize_name
        join award_cloud.activities ac on ac.id=s.activity_id where s.activity_id=event_id;
    elsif p_path ~ '^/activities/[0-9]+/stocks' then
      raise exception '请到物品库存办理出入库，活动预留随名单自动调整';
    elsif (p_method in ('GET','POST') and p_path in ('/activities','/users','/cards/batches'))
      or (p_method='GET' and (p_path in ('/cards/query-logs','/global-claim/qrcode')
        or p_path ~ '^/cards/batches/[0-9]+/(records|qr)$'
        or p_path ~ '^/activities/[0-9]+/(dashboard|qrcode|records|winners|export|claims)$'))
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

revoke all on all functions in schema inventory from public,anon,authenticated;
grant execute on all functions in schema inventory to service_role;
revoke all on function award_cloud.prize_cloud_dispatch(text,text,jsonb,text,text) from public,anon,authenticated;
grant execute on function award_cloud.prize_cloud_dispatch(text,text,jsonb,text,text) to service_role;
revoke execute on function award_cloud.stock_delta(bigint,text,integer) from service_role;

-- Invalidate cached plans for the caller after renaming its previous target.
alter function public.prize_cloud_api(text,text,jsonb,text,text) set search_path=award_cloud,extensions,pg_temp;
