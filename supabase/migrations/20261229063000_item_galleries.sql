set local lock_timeout='5s';
-- image_key remains the cover for existing clients. Only additional photos are stored here.
alter table inventory.items add column extra_images text[] not null default '{}',
  add constraint gallery_size check (cardinality(extra_images)<=8 and (image_key is not null or cardinality(extra_images)=0));
create or replace view inventory.visible_items with (security_invoker=true,security_barrier=true) as
  select i.* from inventory.items i
  where i.private_owner_id is null or i.private_owner_id=(select inventory.stock_owner_id());

create function inventory.store_gallery(images jsonb) returns text[]
language plpgsql security invoker set search_path=pg_catalog,inventory,pg_temp as $$
declare picture text; keys text[]:='{}'; k text;
begin
  if jsonb_typeof(images)='string' then images:=jsonb_build_array(images); end if;
  if jsonb_typeof(images) is distinct from 'array' or jsonb_array_length(images) not between 1 and 9 then
    raise exception '请上传 1 到 9 张图片';
  end if;
  for picture in select jsonb_array_elements_text(images) loop
    k:=inventory.store_shop_image(picture);
    if not k=any(keys) then keys:=array_append(keys,k); end if;
  end loop;
  return keys;
end $$;
revoke all on function inventory.store_gallery(jsonb) from public,anon,authenticated;
grant execute on function inventory.store_gallery(jsonb) to service_role;

-- Change only photo storage in existing transactions, retaining revision checks, private ownership and audit.
do $$
declare src text; patch record; pair text[];
begin
  for patch in select * from (values
    ('inventory.put_item(jsonb,bigint)',array[
      [$a$v_image text;$a$,$b$v_image text; photos text[]:='{}';$b$],
      [$a$v_image:=inventory.store_shop_image(p_body->>'image');$a$,$b$photos:=inventory.store_gallery(p_body->'image'); v_image:=photos[1];$b$],
      [$a$image_key,private_owner_id)$a$,$b$image_key,private_owner_id,extra_images)$b$],
      [$a$v_image,owner_id)$a$,$b$v_image,owner_id,photos[2:9])$b$],
      [$a$image_key=v_image,$a$,$b$image_key=v_image,extra_images=case when p_body ? 'image' then photos[2:9] else i.extra_images end,$b$]
    ]),
    ('inventory.shop_configure_single(jsonb)',array[
      [$a$k text;$a$,$b$k text; photos text[]:='{}';$b$],
      [$a$k:=inventory.store_shop_image(p->>'image');$a$,$b$photos:=inventory.store_gallery(p->'image'); k:=photos[1];$b$],
      [$a$image_key=k,$a$,$b$image_key=k,extra_images=case when p ? 'image' then photos[2:9] else i.extra_images end,$b$]
    ]),
    ('inventory.shop_configure(jsonb)',array[
      [$a$k text;$a$,$b$k text; photos text[]:='{}';$b$],
      [$a$k:=inventory.store_shop_image(p->>'image');$a$,$b$photos:=inventory.store_gallery(p->'image'); k:=photos[1];$b$],
      [$a$image_key=case$a$,$b$extra_images=case when p ? 'image' then photos[2:9] else i.extra_images end, image_key=case$b$]
    ]),
    ('inventory.shop_images_for(jsonb,boolean)',array[
      [$a$where i.image_key=f.key and$a$,$b$where (i.image_key=f.key or f.key=any(i.extra_images)) and$b$]
    ]),
    ('inventory.shop_public(text,jsonb)',array[
      [$a$'enabled',i.shop_enabled)$a$,$b$'enabled',i.shop_enabled) || case when cardinality(i.extra_images)>0 then jsonb_build_object('extra_images',i.extra_images) else '{}'::jsonb end$b$]
    ])
  ) as patches(signature,edits) loop
    src:=pg_get_functiondef(patch.signature::regprocedure);
    foreach pair slice 1 in array patch.edits loop
      if strpos(src,pair[1])=0 then raise exception 'Unexpected function definition %',patch.signature; end if;
      src:=replace(src,pair[1],pair[2]);
    end loop;
    execute src;
  end loop;
end $$;
