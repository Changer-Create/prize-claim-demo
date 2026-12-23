-- Reuse private, content-addressed photos in the existing item transaction.
-- No row backfill, listing changes or separate upload endpoint.
set local lock_timeout='5s';

create or replace function inventory.put_item(p_body jsonb, p_id bigint default null)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,inventory,extensions,pg_temp as $$
declare
  i inventory.items; before_item jsonb; v_image text;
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
  if (p_id is null or p_body ? 'sku') and v_sku !~ '^[A-Z0-9][A-Z0-9._-]{0,39}$' then raise exception '编码请使用字母或数字开头，可包含点、短横线和下划线，最多 40 位'; end if;
  -- The browser only submits compressed content. Never trust an image key from a client.
  if p_body ? 'image' and p_body->'image' <> 'null'::jsonb then
    v_image:=inventory.store_shop_image(p_body->>'image');
  end if;
  if p_id is null then
    insert into inventory.items(sku,name,category,unit,location,note,for_prize,threshold,image_key)
    values(v_sku,v_name,v_category,v_unit,v_location,v_note,v_prize,v_threshold,v_image) returning * into i;
  else
    select * into i from inventory.items where id=p_id for no key update;
    if not found then raise exception '物品不存在'; end if;
    if (p_body->>'revision')::int is distinct from i.revision then raise exception '物品已发生变动，请刷新后重试'; end if;
    -- Older inventory and prize clients still send these fields. Omission preserves their stored values.
    if not (p_body ? 'sku') then v_sku:=i.sku; end if;
    if not (p_body ? 'unit') then v_unit:=i.unit; end if;
    if not (p_body ? 'location') then v_location:=i.location; end if;
    if not (p_body ? 'threshold') then v_threshold:=i.threshold; end if;
    if not (p_body ? 'image') then v_image:=i.image_key; end if;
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
      image_key=v_image,shop_listed=shop_listed and v_active and i.name=v_name,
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

revoke all on function inventory.put_item(jsonb,bigint) from public,anon,authenticated;
grant execute on function inventory.put_item(jsonb,bigint) to service_role;
