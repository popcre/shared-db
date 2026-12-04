-- #4707: the Data Syncing runtime retires orphaned copied items only through
-- the owner function, never by a direct delete, and restores only exact
-- before-image rows. No other role can call the function.
do $test$
begin
  if has_table_privilege('designflow_prod_data_sync_grants', 'plm.designflow_item', 'DELETE') then
    raise exception 'data sync can delete copied items directly';
  end if;
  if not has_function_privilege('designflow_prod_data_sync_grants',
       'plm.designflow_retire_orphan_items(uuid, integer[])', 'EXECUTE')
     or has_function_privilege('authenticated', 'plm.designflow_retire_orphan_items(uuid, integer[])', 'EXECUTE')
     or has_function_privilege('anon', 'plm.designflow_retire_orphan_items(uuid, integer[])', 'EXECUTE') then
    raise exception 'orphan retirement function access is wrong';
  end if;
  if not exists (select from pg_proc where oid = 'plm.designflow_retire_orphan_items(uuid, integer[])'::regprocedure
      and prosecdef and proconfig @> array['search_path=""']) then
    raise exception 'orphan retirement function is not a pinned owner function';
  end if;
  if not exists (select from pg_policies where schemaname = 'plm' and tablename = 'designflow_item'
      and policyname = 'designflow_item_retire_orphan_restore' and cmd = 'INSERT'
      and roles = array['designflow_prod_data_sync_grants']::name[]
      and with_check ilike '%canonical_item_id IS NULL%'
      and with_check ilike '%NOT (EXISTS%itemHeader%item_id_pk = designflow_item.legacy_item_id%'
      and with_check like '%operation = ''delete''%'
      and with_check like '%designflow_reconcile_before_image%' and with_check like '%to_jsonb(designflow_item%') then
    raise exception 'orphan restore policy is missing';
  end if;
  if not exists (select from pg_policies where schemaname = 'plm' and tablename = 'designflow_reconcile_before_image'
      and policyname = 'designflow_reconcile_before_image_insert' and cmd = 'INSERT'
      and roles = array['designflow_prod_data_sync_grants']::name[]
      and with_check like '%to_jsonb(d%') then
    raise exception 'a copied-item delete before-image is not pinned to the current row';
  end if;
end
$test$;

-- The disposable contract harness rolls back these fixtures.
do $test$
declare
  fixture_item_id constant integer := 4707085;
  canonical_id uuid := gen_random_uuid();
  run_id uuid := gen_random_uuid();
  boundary text;
  expected_hint text;
  actual_hint text;
begin
  insert into plm.item (id, source_system, source_id)
    values (canonical_id, 'test_orphan_retirement', canonical_id::text);
  insert into plm.designflow_item (legacy_item_id, match_disposition)
    values (fixture_item_id, 'eligible');

  foreach boundary in array array['linked', 'header', 'licensing'] loop
    expected_hint := 'ITEM_RETIRE_ORPHAN_BLOCKED';
    if boundary = 'linked' then
      update plm.designflow_item set canonical_item_id = canonical_id where legacy_item_id = fixture_item_id;
    elsif boundary = 'header' then
      update plm.designflow_item set canonical_item_id = null where legacy_item_id = fixture_item_id;
      insert into dflow_prod."itemHeader" (item_id_pk) overriding system value values (fixture_item_id);
      expected_hint := 'ITEM_RETIRE_ORPHAN_SET_CHANGED';
    else
      delete from dflow_prod."itemHeader" where item_id_pk = fixture_item_id;
      insert into plm.licensing_status (status, source_system, source_id, designflow_source_item_id)
        values ('legacy_unspecified', 'designflow_licensing_status', fixture_item_id::text, fixture_item_id);
    end if;

    set local role designflow_prod_data_sync_runtime;
    begin
      perform plm.designflow_retire_orphan_items(run_id, array[fixture_item_id]);
      raise exception 'Retirement accepted a protected item (%)', boundary;
    exception when raise_exception then
      get stacked diagnostics actual_hint = pg_exception_hint;
      if actual_hint is distinct from expected_hint then raise; end if;
    end;
    reset role;
  end loop;

  delete from plm.licensing_status where designflow_source_item_id = fixture_item_id;
  set local role designflow_prod_data_sync_runtime;
  begin
    delete from plm.designflow_item where legacy_item_id = fixture_item_id;
    raise exception 'runtime could delete a copied item directly';
  exception when insufficient_privilege then null;
  end;

  begin
    insert into plm.designflow_item (legacy_item_id, match_disposition) values (4707086, 'eligible');
    raise exception 'runtime restored an item without a delete before-image';
  exception when insufficient_privilege then null;
  end;

  if plm.designflow_retire_orphan_items(run_id, array[fixture_item_id]) is distinct from array[fixture_item_id] then
    raise exception 'runtime did not retire the eligible orphan';
  end if;
  insert into plm.designflow_item (legacy_item_id, match_disposition) values (fixture_item_id, 'eligible');
  reset role;
end
$test$;
