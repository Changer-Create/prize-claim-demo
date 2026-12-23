-- Shared stock. The public catalog is empty until an administrator opts in.
set local lock_timeout = '5s';

create table inventory.shop_access (
  singleton boolean primary key default true check (singleton),
  token text not null default encode(extensions.gen_random_bytes(24),'hex') check(token ~ '^[a-f0-9]{48}$'),
  changed_at timestamptz not null default clock_timestamp(),
  changed_by bigint
);
insert into inventory.shop_access default values;
-- Store compressed pictures once per content hash, outside the public Storage API.
create table inventory.shop_images (
  key text primary key check(key ~ '^[a-f0-9]{64}$'),
  content text not null check(octet_length(content) between 40 and 190000),
  created_at timestamptz not null default clock_timestamp()
);
alter table inventory.items
  add column image_key text references inventory.shop_images(key),
  add column shop_category text not null default '其他'
    check(shop_category=btrim(shop_category) and length(shop_category) between 1 and 20 and shop_category<>'全部'),
  add column shop_listed boolean not null default false,
  add column shop_enabled boolean not null default false,
  add column shop_order integer not null default 1000 check(shop_order between 0 and 9999),
  add column shop_reserved integer not null default 0 check(shop_reserved between 0 and reserved),
  drop constraint items_check2,
  add constraint items_prize_reservations check(for_prize or reserved=shop_reserved),
  add constraint items_active_listing check(active or not shop_listed);
create index shop_image_refs on inventory.items(image_key) where image_key is not null;

create table inventory.shop_requests (
  id bigint generated always as identity primary key,
  receipt uuid not null unique,
  item_id bigint not null references inventory.items(id),
  item_name text not null,
  unit text not null,
  quantity integer not null check(quantity between 1 and 100000000),
  applicant text not null check(length(applicant) between 1 and 40),
  department text not null check(length(department) between 1 and 60),
  reason text not null check(length(reason) between 1 and 200),
  status text not null default 'PENDING' check(status in ('PENDING','APPROVED','REJECTED','CANCELLED','ISSUED')),
  created_at timestamptz not null default clock_timestamp(),
  reviewed_at timestamptz, reviewed_by bigint, reviewer text,
  closed_at timestamptz, closed_by bigint, closer text,
  check((status='PENDING')=(reviewed_at is null)),
  check((status in ('ISSUED','CANCELLED'))=(closed_at is not null))
);
create index shop_by_item on inventory.shop_requests(item_id,status);
create index shop_by_status on inventory.shop_requests(status,id desc);
alter table inventory.shop_access enable row level security;
alter table inventory.shop_images enable row level security;
alter table inventory.shop_requests enable row level security;
-- The gateway uses service_role. Browser database roles have no direct access.
create policy shop_access_private on inventory.shop_access for all to service_role using (true) with check (true);
create policy shop_images_private on inventory.shop_images for all to service_role using (true) with check (true);
create policy shop_requests_private on inventory.shop_requests for all to service_role using (true) with check (true);
revoke all on inventory.shop_access,inventory.shop_images,inventory.shop_requests from public,anon,authenticated;
revoke all on sequence inventory.shop_requests_id_seq from public,anon,authenticated;
grant select,update on inventory.shop_access to service_role;
grant select,insert on inventory.shop_images to service_role;
grant select,insert,update on inventory.shop_requests to service_role;
grant usage,select on sequence inventory.shop_requests_id_seq to service_role;

alter table inventory.movements
  add column shop_request_id bigint references inventory.shop_requests(id),
  drop constraint movements_kind_check, drop constraint movements_check2,
  add constraint movements_kind_check check(kind in (
    'OPENING','PURCHASE','RETURN','OTHER_IN','USE','GIFT','SALE','DAMAGE','OTHER_OUT',
    'COUNT','RESERVE','RELEASE','CLAIM','REVERSE','SHOP_HOLD','SHOP_RELEASE','SHOP_ISSUE'
  )),
  add constraint movement_request_link check((kind in ('SHOP_HOLD','SHOP_RELEASE','SHOP_ISSUE'))=(shop_request_id is not null)),
  add constraint movement_amounts check(case
    when kind='CLAIM' then record_id is not null and delta<0 and reserved_delta=delta
    when kind='RESERVE' then delta=0 and reserved_delta>0 and activity_id is not null
    when kind='RELEASE' then delta=0 and reserved_delta<0 and activity_id is not null
    when kind='SHOP_ISSUE' then delta<0 and reserved_delta=delta
    when kind='SHOP_HOLD' then delta=0 and reserved_delta>0
    when kind='SHOP_RELEASE' then delta=0 and reserved_delta<0
    when kind in ('OPENING','PURCHASE','RETURN','OTHER_IN') then delta>0 and reserved_delta=0
    when kind in ('USE','GIFT','SALE','DAMAGE','OTHER_OUT') then delta<0 and reserved_delta=0
    else reserved_delta=0 end);
create unique index shop_single_post on inventory.movements(shop_request_id,kind) where shop_request_id is not null;
create unique index shop_single_close on inventory.movements(shop_request_id) where kind in ('SHOP_RELEASE','SHOP_ISSUE');

-- Shared writer. All types use the same row lock, balance and append-only ledger.
create function inventory.post_entry(
  p_item bigint, p_kind text, p_delta int, p_held int default 0,
  p_party text default '', p_note text default '', p_activity bigint default null,
  p_record bigint default null, p_reverse bigint default null,
  p_shop bigint default null
) returns bigint language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  i inventory.items; movement_id bigint; event_name text;
  shop_change int:=case when p_shop is not null then p_held else 0 end;
begin
  select * into i from inventory.items where id=p_item for no key update;
  if not found or not i.active then raise exception '物品不存在或已停用'; end if;
  if p_kind in ('RESERVE','CLAIM') and not i.for_prize then
    raise exception '“%”未设为可用奖品', i.name;
  end if;
  if i.shop_reserved+shop_change < 0 or i.reserved+p_held < i.shop_reserved+shop_change then raise exception '“%”的预留数量异常，请核对预留明细',i.name; end if;
  if i.on_hand::bigint+p_delta < i.reserved+p_held then
    raise exception '“%”可用 % %，已预留 % %，库存不足，整笔操作已取消',
      i.name,i.available,i.unit,i.reserved,i.unit;
  end if;
  if i.on_hand::bigint+p_delta>1000000000 then raise exception '库存超出上限'; end if;
  if p_activity is not null then select name into event_name from award_cloud.activities where id=p_activity; end if;
  update inventory.items set on_hand=on_hand+p_delta,reserved=reserved+p_held,
    shop_reserved=shop_reserved+shop_change,
    revision=revision+1,updated_at=clock_timestamp() where id=p_item returning * into i;
  insert into inventory.movements(item_id,sku,item_name,unit,kind,delta,reserved_delta,balance,held,
      party,note,actor_id,actor,activity_id,activity_name,record_id,reverses,shop_request_id)
  values(i.id,i.sku,i.name,i.unit,p_kind,p_delta,p_held,i.on_hand,i.reserved,p_party,p_note,
    nullif(current_setting('inventory.actor_id',true),'')::bigint,
    coalesce(nullif(current_setting('inventory.actor',true),''),'员工自领取'),
    p_activity,event_name,p_record,p_reverse,p_shop)
  returning id into movement_id;
  return movement_id;
end $$;

create or replace function inventory.post(
  p_item bigint, p_kind text, p_delta int, p_held int default 0,
  p_party text default '', p_note text default '', p_activity bigint default null,
  p_record bigint default null, p_reverse bigint default null
) returns bigint language sql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
  select inventory.post_entry(p_item,p_kind,p_delta,p_held,p_party,p_note,p_activity,p_record,p_reverse,null)
$$;

create or replace function inventory.put_item(p_body jsonb, p_id bigint default null)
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
    if not v_prize and i.reserved>i.shop_reserved then raise exception '请先释放活动预留再关闭奖品用途'; end if;
    if (v_name<>i.name or not v_active) and exists(select from inventory.shop_requests
       where item_id=p_id and status in ('PENDING','APPROVED')) then
      raise exception '请先处理未完成的申领单，再更名或停用物品';
    end if;
    if v_name<>i.name and exists(select from award_cloud.records where item_id=p_id) then
      raise exception '物品已关联中奖名单，请保留原名称';
    end if;
    if i.unit<>v_unit and exists(select from inventory.movements where item_id=p_id) then
      raise exception '已有流水的物品不能更改计量单位';
    end if;
    before_item:=to_jsonb(i);
    update inventory.items set name=v_name,category=v_category,unit=v_unit,location=v_location,note=v_note,
      shop_listed=shop_listed and v_active and i.name=v_name,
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

create or replace function inventory.write_movement(p_body jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  i inventory.items; prev inventory.movements; movement_id bigint;
  k text := p_body->>'kind'; v_item bigint := (p_body->>'itemId')::bigint;
  q int; party text := btrim(coalesce(p_body->>'party',''));
  note text := btrim(coalesce(p_body->>'note',''));
begin
  if k='REVERSE' then
    select * into prev from inventory.movements where id=(p_body->>'movementId')::bigint;
    if not found or prev.kind in ('CLAIM','RESERVE','RELEASE','REVERSE','SHOP_HOLD','SHOP_RELEASE','SHOP_ISSUE') or prev.delta=0 then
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

create or replace function inventory.read_ledger(p_body jsonb)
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
        or (v_kind='OUT' and m.delta<0) or (v_kind='HOLD' and m.kind in ('RESERVE','RELEASE','SHOP_HOLD','SHOP_RELEASE')))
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

create or replace function inventory.item_detail(p_id bigint)
returns jsonb language sql stable security invoker set search_path=pg_catalog,inventory,pg_temp as $$
  select jsonb_build_object('item',(select to_jsonb(i) from inventory.items i where i.id=p_id),
    'holds',coalesce((select jsonb_agg(s order by s.id desc) from (
      select a.id,a.name,a.status,sum(r.quantity) quantity from award_cloud.records r
      join award_cloud.activities a on a.id=r.activity_id
      where r.item_id=p_id and r.status='WAITING' and a.status<>'ENDED' group by a.id
    ) s),'[]'),
    'shopHolds',coalesce((select jsonb_agg(jsonb_build_object('id',id,'department',department,'applicant',applicant,
      'quantity',quantity) order by id desc) from inventory.shop_requests where item_id=p_id and status='APPROVED'),'[]'),
    'changes',coalesce((select jsonb_agg(c order by c.id desc) from (
      select id,actor,created_at,changes from inventory.item_changes where item_id=p_id order by id desc limit 30
    ) c),'[]'))
$$;

-- Only allow small raster files. The client re-encodes new uploads before submission.
create function inventory.store_shop_image(p_data text)
returns text language plpgsql security invoker set search_path=pg_catalog,inventory,extensions,pg_temp as $$
declare raw bytea; k text;
begin
  if p_data is null or octet_length(p_data) not between 40 and 190000
     or p_data !~ '^data:image/webp;base64,[a-zA-Z0-9+/]+={0,2}$' then
    raise exception '图片应为压缩后的 WebP 格式';
  end if;
  begin
    raw:=decode(split_part(p_data,',',2),'base64');
  exception when invalid_parameter_value or invalid_text_representation then
    raise exception '图片无法读取，请重新上传';
  end;
  if length(raw)<24 or substring(raw from 1 for 4)<>convert_to('RIFF','UTF8')
     or substring(raw from 9 for 7)<>convert_to('WEBPVP8','UTF8')
     or get_byte(raw,15) not in (32,76,88)
     or get_byte(raw,4)+256*get_byte(raw,5)+65536*get_byte(raw,6)+16777216::bigint*get_byte(raw,7)<>length(raw)-8 then
    raise exception '图片无法读取，请重新上传';
  end if;
  k:=encode(extensions.digest(raw,'sha256'),'hex');
  insert into inventory.shop_images(key,content) values(k,p_data) on conflict(key) do nothing;
  return k;
end $$;

create function inventory.shop_images_for(p jsonb, p_staff_view boolean)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog,inventory,pg_temp as $$
begin
  if jsonb_typeof(p->'keys') is distinct from 'array' or jsonb_array_length(p->'keys')>12 then
    raise exception '每次最多加载 12 张图片';
  end if;
  return (select coalesce(jsonb_object_agg(f.key,f.content),'{}') from inventory.shop_images f
    where f.key in (select jsonb_array_elements_text(p->'keys'))
      and exists(select from inventory.items i where i.image_key=f.key and (p_staff_view or (i.active and i.shop_listed))));
end $$;

create function inventory.shop_configure(p jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  i inventory.items; before_item jsonb; k text;
  category_name text:=btrim(p->>'category');
  listed boolean:=(p->>'listed')::boolean;
  enabled boolean:=(p->>'enabled')::boolean;
begin
  select * into i from inventory.items where id=(p->>'itemId')::bigint for no key update;
  if not found then raise exception '物品不存在'; end if;
  if (p->>'revision')::int is distinct from i.revision then raise exception '库存或设置已变化，请刷新后重试'; end if;
  if listed and not i.active then raise exception '请先启用物品再上架'; end if;
  if listed is null or enabled is null or coalesce(category_name,'') in ('','全部')
      or length(category_name)>20 or category_name ~ '[[:cntrl:]]' then raise exception '请核对上架状态与分类'; end if;
  before_item:=to_jsonb(i);
  k:=i.image_key;
  if p ? 'image' then
    if p->'image'='null'::jsonb then k:=null;
    else k:=inventory.store_shop_image(p->>'image'); end if;
  end if;
  update inventory.items set shop_listed=listed,shop_enabled=enabled,shop_category=category_name,
    image_key=k,revision=revision+1,updated_at=clock_timestamp() where id=i.id returning * into i;
  insert into inventory.item_changes(item_id,actor_id,actor,changes)
    values(i.id,current_setting('inventory.actor_id')::bigint,current_setting('inventory.actor'),
      jsonb_build_object('before',before_item,'after',to_jsonb(i)));
  return to_jsonb(i);
end $$;

-- Public responses never include a name, department, reason, receipt or internal stock data for an applicant.
create function inventory.shop_progress(r inventory.shop_requests)
returns jsonb language sql immutable security invoker set search_path=pg_catalog,pg_temp as $$
  select jsonb_build_object('id',r.id,'item_name',r.item_name,'quantity',r.quantity,'unit',r.unit,
    'status',r.status,'created_at',r.created_at)
$$;

create function inventory.shop_apply(p jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  i inventory.items; r inventory.shop_requests;
  rid uuid; item bigint:=(p->>'itemId')::bigint;
  qty int:=inventory.whole(p->>'quantity',1);
  who text:=btrim(p->>'applicant',E' \t\r\n　'); dept text:=btrim(p->>'department',E' \t\r\n　');
  why text:=btrim(p->>'reason',E' \t\r\n　');
begin
  if coalesce(p->>'receipt','') !~ '^[a-f0-9]{8}-[a-f0-9]{4}-4[a-f0-9]{3}-[89ab][a-f0-9]{3}-[a-f0-9]{12}$' then
    raise exception '申领凭证无效，请刷新后重试'; end if;
  if jsonb_typeof(p->'applicant') is distinct from 'string' or jsonb_typeof(p->'department') is distinct from 'string'
    or jsonb_typeof(p->'reason') is distinct from 'string' or length(who) not between 1 and 40
    or length(dept) not between 1 and 60 or length(why) not between 1 and 200
    or who ~ '[[:cntrl:]]' or dept ~ '[[:cntrl:]]' then
    raise exception '请填写姓名、部门和申领原因，并检查长度'; end if;
  rid:=(p->>'receipt')::uuid;
  -- The same receipt may be retried after a lost network response, even after the last unit is allocated.
  perform pg_advisory_xact_lock(hashtextextended(rid::text,726));
  select * into r from inventory.shop_requests where receipt=rid;
  if found then
    if (r.item_id,r.item_name,r.quantity,r.applicant,r.department,r.reason) is distinct from
       (item,p->>'itemName',qty,who,dept,why) then raise exception '这份申领已提交，请到我的申领查看'; end if;
    return inventory.shop_progress(r);
  end if;
  select * into i from inventory.items where id=item and active and shop_listed and shop_enabled for share;
  if not found or i.name is distinct from (p->>'itemName') then raise exception '货品信息已变动或暂停申领，请刷新'; end if;
  if qty>i.available then raise exception '当前可申领 % %，请重新选择数量',i.available,i.unit; end if;
  insert into inventory.shop_requests(receipt,item_id,item_name,unit,quantity,applicant,department,reason)
    values(rid,item,i.name,i.unit,qty,who,dept,why) returning * into r;
  return inventory.shop_progress(r);
end $$;

create function inventory.shop_public(p_path text,p jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
begin
  if p_path='/public/shop/catalog' then
    return (select coalesce(jsonb_agg(jsonb_build_object('id',i.id,'name',i.name,'unit',i.unit,'category',i.shop_category,
      'image_key',i.image_key,'available',i.available,'enabled',i.shop_enabled)
      order by (i.shop_enabled and i.available>0) desc,i.shop_order,i.id),'[]')
      from inventory.items i where i.active and i.shop_listed);
  elsif p_path='/public/shop/images' then
    return inventory.shop_images_for(p,false);
  elsif p_path='/public/shop/apply' then
    return inventory.shop_apply(p);
  elsif p_path='/public/shop/requests' then
    if jsonb_typeof(p->'receipts') is distinct from 'array' or jsonb_array_length(p->'receipts')>100 then
      raise exception '一次最多查询 100 份申领单'; end if;
    return (select coalesce(jsonb_agg(inventory.shop_progress(r) order by r.id desc),'[]')
      from inventory.shop_requests r where receipt in (select value::uuid from jsonb_array_elements_text(p->'receipts')));
  end if;
  raise exception '入口不存在';
end $$;

create function inventory.shop_review(p jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  r inventory.shop_requests; i inventory.items;
  actor_id bigint:=current_setting('inventory.actor_id')::bigint;
  actor text:=current_setting('inventory.actor');
  action text:=p->>'action'; target text; kind text; d int:=0; h int;
begin
  select * into r from inventory.shop_requests where id=(p->>'id')::bigint for update;
  if not found then raise exception '申领单不存在'; end if;
  if r.status='PENDING' and action in ('APPROVE','REJECT') then
    if action='APPROVE' then
      select * into i from inventory.items where id=r.item_id for no key update;
      if not i.active or not i.shop_listed or not i.shop_enabled or i.name<>r.item_name then
        raise exception '该货品已下架或暂停申领，无法通过审批'; end if;
      target:='APPROVED'; kind:='SHOP_HOLD'; h:=r.quantity;
    else
      target:='REJECTED';
    end if;
    update inventory.shop_requests set status=target,reviewed_at=clock_timestamp(),reviewed_by=actor_id,reviewer=actor
      where id=r.id;
  elsif r.status='APPROVED' and action in ('CANCEL','ISSUE') then
    h:=-r.quantity;
    if action='ISSUE' then target:='ISSUED'; kind:='SHOP_ISSUE'; d:=-r.quantity;
    else target:='CANCELLED'; kind:='SHOP_RELEASE'; end if;
    update inventory.shop_requests set status=target,closed_at=clock_timestamp(),closed_by=actor_id,closer=actor
      where id=r.id;
  else
    raise exception '申领状态已经变化或操作无效，请刷新后核对';
  end if;
  if kind is not null then
    perform inventory.post_entry(r.item_id,kind,d,h,r.department||' · '||r.applicant,
      '文创申领 #'||r.id||' '||r.reason,null,null,null,r.id);
  end if;
  return jsonb_build_object('id',r.id,'status',target);
end $$;

create function inventory.shop_inbox(p jsonb)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  state text:=coalesce(p->>'status','');
  term text:=left(lower(btrim(coalesce(p->>'keyword',''))),100);
  pg int:=inventory.whole(coalesce(p->>'page','1'),1,1000000);
  take int:=inventory.whole(coalesce(p->>'size','30'),1,100);
begin
  return (
    with filtered as materialized (
      select r.id from inventory.shop_requests r where (state='' or r.status=state)
        and (term='' or position(term in lower(concat_ws(' ',r.id,r.applicant,r.department,r.item_name,r.reason)))>0)
    ), page as (
      select to_jsonb(r)-'receipt' || jsonb_build_object('available',i.available,
        'enabled',i.active and i.shop_listed and i.shop_enabled) as entry,r.id
      from (select id from filtered order by id desc limit take offset (pg-1)*take) f
      join inventory.shop_requests r on r.id=f.id join inventory.items i on r.item_id=i.id
    )
    select jsonb_build_object('total',(select count(*) from filtered),
      'counts',coalesce((select jsonb_object_agg(status,n) from
        (select status,count(*) n from inventory.shop_requests group by status) s),'{}'),
      'items',coalesce(jsonb_agg(entry order by id desc),'[]')) from page
  );
end $$;

create function inventory.shop_reset(p jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,extensions,pg_temp as $$
declare new_token text;
begin
  update inventory.shop_access set token=encode(extensions.gen_random_bytes(24),'hex'),changed_at=clock_timestamp(),
    changed_by=current_setting('inventory.actor_id')::bigint where singleton and token=p->>'token' returning token into new_token;
  if not found then raise exception '分享链接已变化，请刷新后再操作'; end if;
  return jsonb_build_object('token',new_token);
end $$;

revoke all on function
  inventory.post_entry(bigint,text,integer,integer,text,text,bigint,bigint,bigint,bigint),
  inventory.store_shop_image(text),inventory.shop_images_for(jsonb,boolean),inventory.shop_configure(jsonb),
  inventory.shop_progress(inventory.shop_requests),inventory.shop_apply(jsonb),inventory.shop_public(text,jsonb),
  inventory.shop_review(jsonb),inventory.shop_inbox(jsonb),inventory.shop_reset(jsonb)
  from public,anon,authenticated;
grant execute on function
  inventory.post_entry(bigint,text,integer,integer,text,text,bigint,bigint,bigint,bigint),
  inventory.store_shop_image(text),inventory.shop_images_for(jsonb,boolean),inventory.shop_configure(jsonb),
  inventory.shop_progress(inventory.shop_requests),inventory.shop_apply(jsonb),inventory.shop_public(text,jsonb),
  inventory.shop_review(jsonb),inventory.shop_inbox(jsonb),inventory.shop_reset(jsonb)
  to service_role;

create or replace function award_cloud.prize_cloud_dispatch(p_method text,p_path text,p_body jsonb default '{}',p_session text default '',p_ip text default '')
returns jsonb language plpgsql security invoker set search_path=pg_catalog,award_cloud,extensions,pg_temp as $$
declare
  u award_cloud.users; answer jsonb; event_id bigint; a award_cloud.activities;
  is_ticket boolean; is_public boolean; response jsonb;
  code_token text; single_match boolean; batch_match boolean;
begin
  if p_path='/health' and p_method='GET' then
    return jsonb_build_object('status',200,'body',jsonb_build_object('ok',true,'version','3.3.0-inventory'));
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
    if p_method='POST' and p_path in ('/public/shop/catalog','/public/shop/images','/public/shop/apply','/public/shop/requests') then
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
