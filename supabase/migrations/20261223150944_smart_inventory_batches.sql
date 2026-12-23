-- Batch requests share the same administrator checks and idempotency key as a
-- single movement. Only the caller-supplied inventory lines may change.
set local lock_timeout = '5s';

create function inventory.write_movement_batch(p_body jsonb)
returns jsonb language plpgsql security invoker set search_path=pg_catalog,pg_temp as $$
declare
  lines jsonb:=p_body->'rows';
  direction text:=p_body->>'direction';
  k text:=p_body->>'kind';
  entry jsonb;
  line_no integer:=0;
  ids bigint[]:='{}';
  current_id bigint;
  result jsonb;
  movement_ids bigint[]:='{}';
begin
  if jsonb_typeof(lines) is distinct from 'array' then raise exception '请填写出入库明细'; end if;
  if jsonb_array_length(lines) not between 1 and 1000 then raise exception '每批可登记 1 至 1000 种物品'; end if;
  if not coalesce((direction='IN' and k in ('PURCHASE','RETURN','OTHER_IN')) or
     (direction='OUT' and k in ('USE','GIFT','SALE','DAMAGE','OTHER_OUT')),false)
     or p_body ?| array['itemId','movementId','revision','quantity'] then
    raise exception '请分别办理入库和出库，核对本批类型';
  end if;
  for entry in select value from jsonb_array_elements(lines) loop
    line_no:=line_no+1;
    if jsonb_typeof(entry) is distinct from 'object'
       or not coalesce((entry->>'itemId') ~ '^[1-9][0-9]{0,17}$',false)
       or not coalesce((entry->>'revision') ~ '^[1-9][0-9]{0,9}$',false)
       or entry ?| array['kind','direction','movementId','rows']
       or (entry ? 'party' and jsonb_typeof(entry->'party')<>'string')
       or (entry ? 'note' and jsonb_typeof(entry->'note')<>'string') then
      raise exception '第 % 行物品、版本或明细格式无效',line_no;
    end if;
    current_id:=(entry->>'itemId')::bigint;
    if current_id=any(ids) then raise exception '第 % 行物品重复，请合并数量',line_no; end if;
    ids:=array_append(ids,current_id);
  end loop;

  -- Stable lock order also covers batches submitted in opposite row order.
  perform i.id from inventory.items i where i.id=any(ids) order by i.id for no key update;
  line_no:=0;
  for entry in select value from jsonb_array_elements(lines) loop
    line_no:=line_no+1;
    begin
      result:=inventory.write_movement(entry||jsonb_build_object('kind',k));
      movement_ids:=array_append(movement_ids,(result->>'id')::bigint);
    exception
      when raise_exception then raise exception '第 % 行：%',line_no,sqlerrm;
      when check_violation or invalid_text_representation or numeric_value_out_of_range then
        raise exception '第 % 行数量、版本或文字长度有误，整批未登记',line_no;
    end;
  end loop;
  return jsonb_build_object('count',line_no,'movementIds',movement_ids);
end $$;
revoke all on function inventory.write_movement_batch(jsonb) from public,anon,authenticated;
grant execute on function inventory.write_movement_batch(jsonb) to service_role;

create or replace function inventory.change(principal bigint, p_path text, p_body jsonb)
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
  elsif p_path='/inventory/movements' and p_body ? 'rows' then answer:=inventory.write_movement_batch(p_body);
  elsif p_path='/inventory/movements' then answer:=inventory.write_movement(p_body);
  else raise exception '不支持此操作';
  end if;
  update inventory.requests set result=answer where actor_id=principal and request_id=key;
  return answer;
end $$;
