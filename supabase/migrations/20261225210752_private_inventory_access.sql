-- Private stock belongs to the authenticated, unique super administrator.
-- The gateway uses service_role, so application role checks must run inside the RPC.
set local lock_timeout = '5s';

alter table inventory.items
  add column private_owner_id bigint references award_cloud.users(id) on delete restrict,
  add constraint private_stock_only check (private_owner_id is null or
    (not shop_listed and not shop_enabled and not for_prize and reserved=0));
create index private_stock_owner on inventory.items(private_owner_id) where private_owner_id is not null;

-- actor_id comes only from the validated, versioned award_cloud session.
create function inventory.stock_owner_id() returns bigint
language sql stable security invoker set search_path=pg_catalog,pg_temp as $$
  select id from award_cloud.users where role='SUPER_ADMIN'
    and id=nullif(current_setting('inventory.actor_id',true),'')::bigint
$$;
revoke all on function inventory.stock_owner_id() from public,anon,authenticated;
grant execute on function inventory.stock_owner_id() to service_role;

-- Apply visibility before totals, pagination, daily trends and latest-entry limits.
create view inventory.visible_items with (security_invoker=true,security_barrier=true) as
  select i.* from inventory.items i
  where i.private_owner_id is null or i.private_owner_id=(select inventory.stock_owner_id());
create view inventory.visible_movements with (security_invoker=true,security_barrier=true) as
  select m.* from inventory.movements m join inventory.visible_items i on i.id=m.item_id;
revoke all on inventory.visible_items, inventory.visible_movements from public,anon,authenticated;
grant select on inventory.visible_items, inventory.visible_movements to service_role;

-- Keep the current routines, signatures, caller permissions and bookkeeping.
-- Each change requires the exact deployed body and the expected substitution.
do $upgrade$
declare
  patch record; src text; digest text; n integer;
begin
  for patch in select * from (values
    ('inventory.overview()','96a8bd14c966533baf30842c0c0b58d2',array[
      [$a$from inventory.items i$a$,
       $b$from inventory.visible_items i$b$],
      [$a$from inventory.movements$a$,
       $b$from inventory.visible_movements$b$]
    ]),
    ('inventory.read_ledger(jsonb)','54c66fa1e5f0d539e70ee3a5b8b08c68',array[
      [$a$from inventory.movements$a$,
       $b$from inventory.visible_movements$b$],
      [$a$join inventory.movements$a$,
       $b$join inventory.visible_movements$b$]
    ]),
    ('inventory.item_detail(bigint)','0ce4a67a3cf19194be50312a29dfb902',array[
      [$a$from inventory.items i where i.id=p_id$a$,
       $b$from inventory.visible_items i where i.id=p_id$b$],
      [$a$    ) c),'[]'))$a$,
       $b$    ) c),'[]'))
  where exists (select from inventory.visible_items where id=p_id)$b$]
    ]),
    ('inventory.shop_images_for(jsonb,boolean)','7e6d6b0d32ce6f36eb3be93c55af09fe',array[
      [$a$from inventory.items i where i.image_key$a$,
       $b$from inventory.visible_items i where i.image_key$b$]
    ]),
    ('inventory.put_item(jsonb,bigint)','04222cc6a81ad61ecb59055205a753f3',array[
      [$a$i inventory.items; before_item jsonb; v_image text;$a$,
       $b$i inventory.items; before_item jsonb; v_image text; owner_id bigint;$b$],
      [$a$    insert into inventory.items(sku,name,category,unit,location,note,for_prize,threshold,image_key)
    values(v_sku,v_name,v_category,v_unit,v_location,v_note,v_prize,v_threshold,v_image) returning * into i;$a$,
       $b$    -- The client can request private creation but never choose or change the owner.
    if (p_body->>'private_stock')::boolean then
      owner_id:=inventory.stock_owner_id();
      if owner_id is null then raise exception '仅超级管理员可建立私有库存'; end if;
      if v_prize then raise exception '私有库存不可作奖品'; end if;
    end if;
    insert into inventory.items(sku,name,category,unit,location,note,for_prize,threshold,image_key,private_owner_id)
    values(v_sku,v_name,v_category,v_unit,v_location,v_note,v_prize,v_threshold,v_image,owner_id) returning * into i;$b$],
      [$a$from inventory.items where id=p_id for no key update;$a$,
       $b$from inventory.items where id=p_id
      and (private_owner_id is null or private_owner_id=(select inventory.stock_owner_id())) for no key update;$b$],
      [$a$    if not (p_body ? 'sku')$a$,
       $b$    if i.private_owner_id is not null and v_prize then raise exception '私有库存不可作奖品'; end if;
    if p_body ? 'private_stock' and (p_body->>'private_stock')::boolean is distinct from (i.private_owner_id is not null)
      then raise exception '不支持更改库存可见范围'; end if;
    if not (p_body ? 'sku')$b$]
    ]),
    ('inventory.write_movement(jsonb)','8ba0fae3de3cf9ba2664adc47e72c74d',array[
      [$a$select * into prev from inventory.movements where$a$,
       $b$select * into prev from inventory.visible_movements where$b$],
      [$a$from inventory.items where id=v_item for no key update;$a$,
       $b$from inventory.items where id=v_item
      and (private_owner_id is null or private_owner_id=(select inventory.stock_owner_id())) for no key update;$b$]
    ]),
    ('inventory.write_movement_batch(jsonb)','aef5399ee8928279103e2af8290547b7',array[
      [$a$where i.id=any(ids) order by i.id for no key update;$a$,
       $b$where i.id=any(ids)
    and (i.private_owner_id is null or i.private_owner_id=(select inventory.stock_owner_id()))
    order by i.id for no key update;$b$]
    ]),
    ('inventory.post_entry(bigint,text,integer,integer,text,text,bigint,bigint,bigint,bigint)','f8471b238c78d72852cf141fdf42bcc6',array[
      [$a$from inventory.items where id=p_item for no key update;$a$,
       $b$from inventory.items where id=p_item
      and (private_owner_id is null or private_owner_id=(select inventory.stock_owner_id())) for no key update;$b$]
    ]),
    ('inventory.shop_configure(jsonb)','d9dd0ca32785def2d65b8adcc8dad522',array[
      [$a$where id=(p->>'itemId')::bigint for no key update;$a$,
       $b$where id=(p->>'itemId')::bigint
    and private_owner_id is null for no key update;$b$]
    ]),
    ('inventory.allocate_prizes(bigint,jsonb)','52a11be962c434a58411022759375648',array[
      [$a$where id=line.item_id for no key update;$a$,
       $b$where id=line.item_id and private_owner_id is null for no key update;$b$],
      [$a$join inventory.items it on it.id=$a$,
       $b$join inventory.items it on it.private_owner_id is null and it.id=$b$]
    ]),
    ('inventory.bind_item()','b90439d8f15364b2a01afbc50b93ddc6',array[
      [$a$where lower(name)=lower(btrim(new.prize_name))$a$,
       $b$where private_owner_id is null and lower(name)=lower(btrim(new.prize_name))$b$]
    ]),
    ('award_cloud.prize_cloud_dispatch(text,text,jsonb,text,text)','4e3c0cd038345ee55346eb7184c6b1e6',array[
      [$a$  if not is_public then$a$,
       $b$  -- Never reuse an earlier call's principal on a public route within the same transaction.
  perform set_config('inventory.actor_id','',true);
  perform set_config('inventory.actor','',true);
  if not is_public then$b$],
      [$a$join inventory.items i on i.name=s.prize_name$a$,
       $b$join inventory.items i on i.private_owner_id is null and i.name=s.prize_name$b$]
    ])
  ) as changes(signature,expected,edits) loop
    select replace(pg_get_functiondef(oid),chr(13),''),md5(replace(prosrc,chr(13),''))
      into src,digest from pg_proc where oid=patch.signature::regprocedure;
    if digest is distinct from patch.expected then
      raise exception 'Unexpected private stock migration baseline: %',patch.signature;
    end if;
    for n in 1..array_length(patch.edits,1) loop
      if strpos(src,patch.edits[n][1])=0 then
        raise exception 'Missing private stock edit % for %',n,patch.signature;
      end if;
      src:=replace(src,patch.edits[n][1],patch.edits[n][2]);
    end loop;
    execute src;
  end loop;
end $upgrade$;
