-- u2giants/popdam3#2175: an update that names only licensor_id, property_id or
-- customer_id refreshes the style group's search record with the derived names.
--
-- Runs against a THROWAWAY local Supabase stack inside `begin; ... rollback;`
-- (.github/workflows/database-contract-tests.yml). Every value is invented.

create function pg_temp.sr_auth(p_table regclass, p_cols text[]) returns void
language sql as $f$
  insert into plm.licensing_write_authorization
    (backend_pid, transaction_id, target_table, write_kind, plan_id, plan_hash, actor, protected_columns, expires_at)
  values (pg_backend_pid(), txid_current(), p_table, 'canonical_merge', gen_random_uuid(), repeat('c',64),
          'sr-contract-test', p_cols, clock_timestamp() + interval '5 minutes');
$f$;

do $$
declare
  v_lic uuid;
  v_lic2 uuid;
  v_prop uuid;
  v_prop2 uuid;
  v_cust uuid;
  v_sg uuid;
  v_cols text[];
  d record;
begin
  -- 1. Nothing the trigger watched before was dropped, and the ids were added.
  select array_agg(a.attname::text) into v_cols
    from pg_trigger t
    join pg_attribute a on a.attrelid = t.tgrelid and a.attnum = any (t.tgattr::int2[])
   where t.tgrelid = 'public.style_groups'::regclass
     and t.tgname = 'trg_dam_search_style_groups_refresh'
     and t.tgenabled = 'O'
     and t.tgfoid = 'public.trg_refresh_dam_style_group_search_document()'::regprocedure;
  if v_cols is null or not v_cols @> array[
       'sku','folder_path','cover_description','customer','program','licensor_name',
       'property_name','product_category','division_name','mg01_name','mg02_name',
       'mg03_name','size_name','asset_count','workflow_status','is_licensed',
       'primary_thumbnail_url','updated_at','latest_file_date',
       'licensor_id','property_id','customer_id'] then
    raise exception 'SR-1: the refresh trigger is missing, disabled or watches too few columns: %', v_cols;
  end if;

  perform pg_temp.sr_auth('core.licensor', array['name','code','status']);
  insert into core.licensor (name, code) values ('ZZTESTSR Oldlicensor', 'Z9') returning id into v_lic;
  perform pg_temp.sr_auth('core.licensor', array['name','code','status']);
  insert into core.licensor (name, code) values ('ZZTESTSR Newlicensor', 'Z8') returning id into v_lic2;
  perform pg_temp.sr_auth('core.property', array['licensor_id','name','code','status']);
  insert into core.property (licensor_id, name, code) values (v_lic, 'ZZTESTSR Oldproperty', 'ZP') returning id into v_prop;
  perform pg_temp.sr_auth('core.property', array['licensor_id','name','code','status']);
  insert into core.property (licensor_id, name, code) values (v_lic2, 'ZZTESTSR Newproperty', 'ZQ') returning id into v_prop2;
  insert into core.customer (name, display_name) values ('ZZTESTSR Cust Inc', 'ZZTESTSR Newcustomer') returning id into v_cust;

  -- 2. A new group is indexed with the names derived from its ids.
  insert into public.style_groups (sku, folder_path, licensor_id, property_id)
  values ('ZZTESTSR-SKU-1', '/zztestsr/1', v_lic, v_prop) returning id into v_sg;
  select * into d from public.dam_search_documents where document_type = 'style_group' and entity_id = v_sg;
  if d.search_text is null or d.search_text not like '%Oldlicensor%' or d.search_text not like '%Oldproperty%' then
    raise exception 'SR-2: the new group was not indexed with its names: %', d.search_text;
  end if;

  -- 3 to 5. Each id on its own.
  update public.style_groups set licensor_id = v_lic2 where id = v_sg;
  select * into d from public.dam_search_documents where document_type = 'style_group' and entity_id = v_sg;
  if d.search_text not like '%Newlicensor%' or d.search_text like '%Oldlicensor%'
     or d.metadata->>'licensor_name' is distinct from 'ZZTESTSR Newlicensor' then
    raise exception 'SR-3: a licensor_id change did not reach search: % %', d.search_text, d.metadata;
  end if;

  update public.style_groups set property_id = v_prop2 where id = v_sg;
  select * into d from public.dam_search_documents where document_type = 'style_group' and entity_id = v_sg;
  if d.search_text not like '%Newproperty%' or d.search_text like '%Oldproperty%'
     or d.metadata->>'property_name' is distinct from 'ZZTESTSR Newproperty' then
    raise exception 'SR-4: a property_id change did not reach search: % %', d.search_text, d.metadata;
  end if;

  update public.style_groups set customer_id = v_cust where id = v_sg;
  select * into d from public.dam_search_documents where document_type = 'style_group' and entity_id = v_sg;
  if d.customer is distinct from 'ZZTESTSR Newcustomer' then
    raise exception 'SR-5: a customer_id change did not reach search: %', d.customer;
  end if;
end $$;
