set local lock_timeout = '5s';
-- Keep one request per stock movement and one public receipt per order.
alter table inventory.shop_requests add column order_id bigint references inventory.shop_requests(id);
create unique index shop_order_items on inventory.shop_requests(order_id,item_id) where order_id is not null;

-- Keep the original entry point OIDs, including for existing dispatcher plans.
do $$
declare n text; src text;
begin
  foreach n in array array['shop_apply','shop_review','shop_configure'] loop
    src:=pg_get_functiondef(('inventory.'||n||'(jsonb)')::regprocedure);
    if n='shop_review' then
      src:=replace(src,'#''||r.id||','#''||coalesce(r.order_id,r.id)||');
    end if;
    execute replace(src,'FUNCTION inventory.'||n||'(','FUNCTION inventory.'||n||'_single(');
    execute format('revoke all on function inventory.%I(jsonb) from public,anon,authenticated',n||'_single');
    execute format('grant execute on function inventory.%I(jsonb) to service_role',n||'_single');
  end loop;
end $$;

create or replace function inventory.shop_progress(r inventory.shop_requests)
returns jsonb language sql stable security invoker set search_path=pg_catalog,inventory,pg_temp as $$
  select jsonb_build_object('id',coalesce(r.order_id,r.id),'item_name',r.item_name,'quantity',r.quantity,'unit',r.unit,
    'status',r.status,'created_at',r.created_at)
    || case when r.order_id is null then '{}'::jsonb else jsonb_build_object('lines',(
      select jsonb_agg(jsonb_build_object('item_name',l.item_name,'quantity',l.quantity,'unit',l.unit) order by l.id)
      from inventory.shop_requests l where l.order_id=r.order_id)) end
$$;

create or replace function inventory.shop_apply(p jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  rid uuid; r inventory.shop_requests; line jsonb; ids bigint[]:='{}'; result jsonb;
  common jsonb:=p-'lines'-'receipt'; n int; pos int:=0;
begin
  if not p ? 'lines' then return inventory.shop_apply_single(p); end if;
  if jsonb_typeof(p->'lines') is distinct from 'array' then raise exception '请核对申领单'; end if;
  n:=jsonb_array_length(p->'lines');
  if n not between 1 and 100 or (select count(distinct (value->>'itemId')::bigint)
    from jsonb_array_elements(p->'lines'))<>n then raise exception '请合并重复规格，每单可选 1 至 100 项'; end if;
  rid:=(p->>'receipt')::uuid;
  if rid is null or rid::text<>p->>'receipt' then raise exception '申领凭证无效'; end if;
  perform pg_advisory_xact_lock(hashtextextended(rid::text,726));
  select * into r from inventory.shop_requests where receipt=rid;
  if found then
    if (select jsonb_agg(jsonb_build_object('itemId',item_id,'itemName',item_name,'quantity',quantity) order by id)
        from inventory.shop_requests where id=r.id or order_id=r.id) is distinct from p->'lines'
      then raise exception '这份申领已提交，请到我的申领查看'; end if;
    return inventory.shop_apply_single(common||(p->'lines'->0)||jsonb_build_object('receipt',rid));
  end if;
  perform 1 from inventory.items where id in (select (value->>'itemId')::bigint from jsonb_array_elements(p->'lines'))
    and active and shop_listed and shop_enabled order by id for share;
  for line in select value from jsonb_array_elements(p->'lines') loop
    pos:=pos+1;
    begin
      result:=inventory.shop_apply_single(common||jsonb_build_object('receipt',case when pos=1 then rid else gen_random_uuid() end,
        'itemId',line->'itemId','itemName',line->'itemName','quantity',line->'quantity'));
    exception when raise_exception then
      raise exception '第 % 项 % · %',pos,left(line->>'itemName',80),sqlerrm;
    end;
    ids:=array_append(ids,(result->>'id')::bigint);
  end loop;
  if n=1 then return result; end if;
  update inventory.shop_requests set order_id=ids[1] where id=any(ids);
  select * into r from inventory.shop_requests where id=ids[1];
  return inventory.shop_progress(r);
end $$;

create or replace function inventory.shop_review(p jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  head bigint:=(p->>'id')::bigint; parent bigint; l inventory.shop_requests; result jsonb;
begin
  select order_id into parent from inventory.shop_requests where id=head for update;
  if parent is null then return inventory.shop_review_single(p); end if;
  if parent<>head or (p->>'lineCount')::int is distinct from
      (select count(*)::int from inventory.shop_requests where order_id=head) then
    raise exception '请刷新并核对整张申领单'; end if;
  perform 1 from inventory.items where id in (select item_id from inventory.shop_requests where order_id=head)
    order by id for no key update;
  for l in select * from inventory.shop_requests where order_id=head order by id loop
    begin
      result:=inventory.shop_review_single(p||jsonb_build_object('id',l.id));
    exception when raise_exception then raise exception '% · %',l.item_name,sqlerrm;
    end;
  end loop;
  return result||jsonb_build_object('id',head);
end $$;

create or replace function inventory.shop_inbox(p jsonb)
returns jsonb language plpgsql stable security invoker set search_path=pg_catalog,inventory,pg_temp as $$

declare
  state text:=coalesce(p->>'status','');
  term text:=left(lower(btrim(coalesce(p->>'keyword',''))),100);
  pg int:=inventory.whole(coalesce(p->>'page','1'),1,1000000);
  take int:=inventory.whole(coalesce(p->>'size','30'),1,100);
begin
  return (
    with filtered as materialized (
      select distinct coalesce(r.order_id,r.id) as id from inventory.shop_requests r where (state='' or r.status=state)
        and (term='' or position(term in lower(concat_ws(' ',r.id,r.applicant,r.department,r.item_name,r.reason)))>0)
    ), page as (
      select to_jsonb(r)-'receipt' || jsonb_build_object('available',i.available,
        'enabled',i.active and i.shop_listed and i.shop_enabled) ||
        case when r.order_id is null then '{}'::jsonb else jsonb_build_object('lines',(
          select jsonb_agg(jsonb_build_object('item_name',l.item_name,'quantity',l.quantity,'unit',l.unit,
            'available',j.available,'enabled',j.active and j.shop_listed and j.shop_enabled and j.name=l.item_name) order by l.id)
          from inventory.shop_requests l join inventory.items j on j.id=l.item_id where l.order_id=r.id)) end as entry,r.id
      from (select id from filtered order by id desc limit take offset (pg-1)*take) f
      join inventory.shop_requests r on r.id=f.id join inventory.items i on r.item_id=i.id
    )
    select jsonb_build_object('total',(select count(*) from filtered),
      'counts',coalesce((select jsonb_object_agg(status,n) from
        (select status,count(*) n from inventory.shop_requests where order_id is null or id=order_id group by status) s),'{}'),
      'items',coalesce(jsonb_agg(entry order by id desc),'[]')) from page
  );
end  $$;

-- One image is compressed and stored once per chosen scope, regardless of size count.
create or replace function inventory.shop_configure(p jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare
  v record; i inventory.items; before_item jsonb; k text; n int;
begin
  if not p ? 'rows' then return inventory.shop_configure_single(p); end if;
  n:=jsonb_array_length(p->'rows');
  if n not between 1 and 1000 or not (p ?| array['listed','enabled','image'])
    or (p ? 'listed' and jsonb_typeof(p->'listed')<>'boolean')
    or (p ? 'enabled' and jsonb_typeof(p->'enabled')<>'boolean') then
    raise exception '请核对修改范围和设置'; end if;
  if p ? 'image' and p->'image'<>'null'::jsonb then
    k:=inventory.store_shop_image(p->>'image');
  end if;
  for v in select * from jsonb_to_recordset(p->'rows') as t(id bigint,revision integer) order by id loop
    select * into i from inventory.items where id=v.id and (private_owner_id is null or
      (private_owner_id=inventory.stock_owner_id() and not (p ?| array['listed','enabled']))) for no key update;
    if not found then raise exception '物品不存在或无法上架'; end if;
    if v.revision is distinct from i.revision then raise exception '% 已变化，请刷新后重试',i.name; end if;
    if (p->>'listed')::boolean and not i.active then raise exception '请先启用 % 再上架',i.name; end if;
    before_item:=to_jsonb(i);
    update inventory.items set shop_listed=coalesce((p->>'listed')::boolean,i.shop_listed),
      shop_enabled=coalesce((p->>'enabled')::boolean,i.shop_enabled),
      image_key=case when p ? 'image' then k else i.image_key end,
      revision=revision+1,updated_at=clock_timestamp() where id=i.id returning * into i;
    insert into inventory.item_changes(item_id,actor_id,actor,changes)
      values(i.id,current_setting('inventory.actor_id')::bigint,current_setting('inventory.actor'),
        jsonb_build_object('before',before_item,'after',to_jsonb(i)));
  end loop;
  return jsonb_build_object('updated',n);
end $$;

-- Show the same order number in the stock drill-down while keeping owner visibility checks.
do $$
declare src text:=pg_get_functiondef('inventory.item_detail(bigint)'::regprocedure);
begin
  execute replace(src,'''id'',id,''department'',department','''id'',coalesce(order_id,id),''department'',department');
end $$;
