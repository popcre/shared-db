-- popcre/shared-db#8187: verify public.asset_licensor_characters is retired,
-- zero routines reference it, and all 6 rewritten functions work via public.asset_characters.
begin;
set local search_path = pg_catalog, public, extensions;

do $test$
declare
  v_lic uuid;
  v_ch uuid;
  v_sg uuid;
  v_a1 uuid;
  v_a2 uuid;
  v_emb text;
  v_txt text;
  v_groups uuid[];
  v_assets uuid[];
  v_prop_groups uuid[];
  v_prop_assets uuid[];
  v_cursor uuid;
  v_done boolean;
begin
  if to_regclass('public.asset_licensor_characters') is not null then
    raise exception '#8187: interim table public.asset_licensor_characters still exists';
  end if;

  if exists (
    select 1 from pg_proc
    where oid in (
      'public.dam_search_named_scope(jsonb,boolean)'::regprocedure,
      'dam.search_text_embedding_input(text,uuid)'::regprocedure,
      'public.refresh_dam_search_asset_document(uuid)'::regprocedure,
      'public.refresh_dam_search_style_group_document(uuid)'::regprocedure,
      'public.propagate_group_tags_batch(uuid,integer)'::regprocedure,
      'public.cleanup_mega_group_tags_batch(uuid,integer,integer)'::regprocedure
    )
      and prosrc ilike '%asset_licensor_characters%'
  ) then
    raise exception '#8187: one of the 6 rewritten functions still references asset_licensor_characters';
  end if;

  -- Check exact privileges across all 6 functions.
  if (select prosecdef from pg_proc where oid = 'public.dam_search_named_scope(jsonb,boolean)'::regprocedure)
     or has_function_privilege('anon', 'public.dam_search_named_scope(jsonb,boolean)', 'execute')
     or has_function_privilege('authenticated', 'public.dam_search_named_scope(jsonb,boolean)', 'execute')
     or not has_function_privilege('service_role', 'public.dam_search_named_scope(jsonb,boolean)', 'execute') then
    raise exception '#8187: dam_search_named_scope privileges wrong';
  end if;

  if not (select prosecdef from pg_proc where oid = 'dam.search_text_embedding_input(text,uuid)'::regprocedure)
     or has_function_privilege('anon', 'dam.search_text_embedding_input(text,uuid)', 'execute')
     or has_function_privilege('authenticated', 'dam.search_text_embedding_input(text,uuid)', 'execute')
     or not has_function_privilege('service_role', 'dam.search_text_embedding_input(text,uuid)', 'execute') then
    raise exception '#8187: dam.search_text_embedding_input privileges wrong';
  end if;

  if not (select prosecdef from pg_proc where oid = 'public.refresh_dam_search_asset_document(uuid)'::regprocedure)
     or has_function_privilege('anon', 'public.refresh_dam_search_asset_document(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'public.refresh_dam_search_asset_document(uuid)', 'execute')
     or not has_function_privilege('service_role', 'public.refresh_dam_search_asset_document(uuid)', 'execute') then
    raise exception '#8187: refresh_dam_search_asset_document privileges wrong';
  end if;

  if not (select prosecdef from pg_proc where oid = 'public.refresh_dam_search_style_group_document(uuid)'::regprocedure)
     or has_function_privilege('anon', 'public.refresh_dam_search_style_group_document(uuid)', 'execute')
     or not has_function_privilege('authenticated', 'public.refresh_dam_search_style_group_document(uuid)', 'execute')
     or not has_function_privilege('service_role', 'public.refresh_dam_search_style_group_document(uuid)', 'execute') then
    raise exception '#8187: refresh_dam_search_style_group_document privileges wrong';
  end if;

  if not (select prosecdef from pg_proc where oid = 'public.propagate_group_tags_batch(uuid,integer)'::regprocedure)
     or has_function_privilege('anon', 'public.propagate_group_tags_batch(uuid,integer)', 'execute')
     or not has_function_privilege('authenticated', 'public.propagate_group_tags_batch(uuid,integer)', 'execute')
     or not has_function_privilege('service_role', 'public.propagate_group_tags_batch(uuid,integer)', 'execute') then
    raise exception '#8187: propagate_group_tags_batch privileges wrong';
  end if;

  if not (select prosecdef from pg_proc where oid = 'public.cleanup_mega_group_tags_batch(uuid,integer,integer)'::regprocedure)
     or has_function_privilege('anon', 'public.cleanup_mega_group_tags_batch(uuid,integer,integer)', 'execute')
     or not has_function_privilege('authenticated', 'public.cleanup_mega_group_tags_batch(uuid,integer,integer)', 'execute')
     or not has_function_privilege('service_role', 'public.cleanup_mega_group_tags_batch(uuid,integer,integer)', 'execute') then
    raise exception '#8187: cleanup_mega_group_tags_batch privileges wrong';
  end if;

  -- Functional test on synthetic rows using public.asset_characters only.
  insert into plm.licensing_write_authorization (
    backend_pid, transaction_id, target_table, write_kind, plan_id, plan_hash,
    actor, protected_columns, expires_at
  ) values (
    pg_backend_pid(), txid_current(), 'core.licensor', 'licensing_review_create',
    '81870000-0000-4000-8000-000000000001', repeat('a', 64),
    'shared-db-8187 synthetic contract', array['name','code','status'],
    clock_timestamp() + interval '1 minute'
  );
  insert into core.licensor (name, code, status)
  values ('ZQ8187 Licensor', 'ZQ8187', 'active')
  returning id into v_lic;

  insert into core.character (licensor_id, name)
  values (v_lic, 'ZQ8187 Fixture Hero')
  returning id into v_ch;

  insert into public.style_groups (sku, folder_path, licensor_id, asset_count)
  values ('ZQ8187SKU', '/zq8187/sku', v_lic, 2)
  returning id into v_sg;

  insert into public.assets (filename, relative_path, file_type, quick_hash, modified_at, file_created_at, thumbnail_url, style_group_id, ai_tagged_at)
  values ('zq8187-a1.pdf', 'zq8187/a1.pdf', 'pdf', 'zq8187-a1', now(), now(), 'https://example.invalid/zq8187-1.png', v_sg, now())
  returning id into v_a1;

  insert into public.assets (filename, relative_path, file_type, quick_hash, modified_at, file_created_at, thumbnail_url, style_group_id, ai_tagged_at)
  values ('zq8187-a2.pdf', 'zq8187/a2.pdf', 'pdf', 'zq8187-a2', now(), now(), 'https://example.invalid/zq8187-2.png', v_sg, null)
  returning id into v_a2;

  insert into public.asset_characters (asset_id, character_id) values (v_a1, v_ch);

  v_emb := dam.search_text_embedding_input('asset', v_a1);
  if v_emb is null or position('ZQ8187 Fixture Hero' in v_emb) = 0 then
    raise exception '#8187: asset embedding input missing character: %', v_emb;
  end if;

  v_emb := dam.search_text_embedding_input('style_group', v_sg);
  if v_emb is null or position('ZQ8187 Fixture Hero' in v_emb) = 0 then
    raise exception '#8187: style_group embedding input missing character: %', v_emb;
  end if;

  perform public.refresh_dam_search_asset_document(v_a1);
  select search_text into v_txt from public.dam_search_documents where document_type = 'asset' and entity_id = v_a1;
  if v_txt is null or position('ZQ8187 Fixture Hero' in v_txt) = 0 then
    raise exception '#8187: refreshed asset search_text missing character';
  end if;

  perform public.refresh_dam_search_style_group_document(v_sg);
  select search_text into v_txt from public.dam_search_documents where document_type = 'style_group' and entity_id = v_sg;
  if v_txt is null or position('ZQ8187 Fixture Hero' in v_txt) = 0 then
    raise exception '#8187: refreshed style_group search_text missing character';
  end if;

  select character_groups, character_assets, property_groups, property_assets
  into v_groups, v_assets, v_prop_groups, v_prop_assets
  from public.dam_search_named_scope(jsonb_build_object('requiredCharacterIds', jsonb_build_array(v_ch)), true);
  if coalesce(v_groups @> array[v_sg], false) is not true
     or coalesce(v_assets @> array[v_a1], false) is not true then
    raise exception '#8187: dam_search_named_scope missing group % or asset % (got %, %)', v_sg, v_a1, v_groups, v_assets;
  end if;

  select max(id) into v_cursor from public.style_groups where id < v_sg;
  perform * from public.propagate_group_tags_batch(v_cursor, 1);
  if not exists (select 1 from public.asset_characters where asset_id = v_a2 and character_id = v_ch) then
    raise exception '#8187: propagate_group_tags_batch did not propagate link to untagged sibling';
  end if;

  perform * from public.cleanup_mega_group_tags_batch(v_cursor, 1, 1);
  if exists (select 1 from public.asset_characters where asset_id = v_a2 and character_id = v_ch) then
    raise exception '#8187: cleanup_mega_group_tags_batch did not clear propagated link on untagged sibling';
  end if;
  if not exists (select 1 from public.asset_characters where asset_id = v_a1 and character_id = v_ch) then
    raise exception '#8187: cleanup_mega_group_tags_batch removed link on directly tagged asset';
  end if;
end $test$;

rollback;
