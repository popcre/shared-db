-- #4707: the Data Syncing runtime changes a copy's canonical link only through
-- the owner relink functions; the relink log is private; the product-type
-- rule maps MG01 to the licensed division (2026-08-19 ruling).
do $test$
declare
  fn text;
begin
  if to_regclass('plm.designflow_item') is null
     or to_regrole('designflow_prod_data_sync_grants') is null then
    return;
  end if;
  foreach fn in array array['plm.designflow_relink_items(uuid, jsonb)',
      'plm.designflow_relink_items_rollback(uuid)', 'plm.designflow_product_type_division(text)'] loop
    if not has_function_privilege('designflow_prod_data_sync_grants', fn, 'EXECUTE')
       or has_function_privilege('authenticated', fn, 'EXECUTE')
       or has_function_privilege('anon', fn, 'EXECUTE') then
      raise exception 'relink function access wrong: %', fn;
    end if;
  end loop;
  if exists (select from pg_proc where oid in ('plm.designflow_relink_items(uuid, jsonb)'::regprocedure,
      'plm.designflow_relink_items_rollback(uuid)'::regprocedure)
      and not (prosecdef and proconfig @> array['search_path=""'])) then
    raise exception 'relink functions are not pinned owner functions';
  end if;
  if has_table_privilege('designflow_prod_data_sync_grants', 'plm.designflow_relink_log', 'SELECT')
     or has_table_privilege('designflow_prod_data_sync_grants', 'plm.designflow_relink_log', 'INSERT')
     or has_table_privilege('authenticated', 'plm.designflow_relink_log', 'SELECT') then
    raise exception 'relink log is not private';
  end if;
  if plm.designflow_product_type_division('v') <> 'SP001' or plm.designflow_product_type_division('P') <> 'SP001'
     or plm.designflow_product_type_division('A') <> 'CW001' or plm.designflow_product_type_division('M') <> 'CW001'
     or plm.designflow_product_type_division('Z') is not null then
    raise exception 'product type division mapping wrong';
  end if;
  begin
    perform plm.designflow_relink_items(gen_random_uuid(), '[]'::jsonb);
    raise exception 'empty relink list accepted';
  exception when raise_exception then
    if sqlerrm = 'empty relink list accepted' then raise; end if;
  end;
end
$test$;

-- The disposable database harness rolls fixture writes back.
do $test$
declare
  run uuid := gen_random_uuid();
  fill uuid := gen_random_uuid();
  old_item uuid := gen_random_uuid();
  destination uuid := gen_random_uuid();
  attachment_file uuid := gen_random_uuid();
  fill_number text := 'fill-' || run;
  move_number text := 'move-' || run;
  plan jsonb;
  fill_before jsonb;
  move_before jsonb;
  refusal text;
begin
  if to_regclass('plm.designflow_item') is null
     or to_regrole('designflow_prod_data_sync_grants') is null then
    return;
  end if;
  begin
    perform plm.designflow_relink_items_rollback(run);
    raise exception 'rollback accepted an unknown run id';
  exception when raise_exception then
    get stacked diagnostics refusal = pg_exception_hint;
    if refusal is distinct from 'ITEM_RELINK_UNKNOWN_RUN' then raise; end if;
  end;

  insert into plm.item (id, source_system, source_id, item_number, raw) values
    (fill, 'coldlion', fill::text, fill_number, '{"divisionCode":"CW001","nonInventoryItem":"N"}'),
    (old_item, 'coldlion', old_item::text, move_number, '{"divisionCode":"CW001"}'),
    (destination, 'coldlion', destination::text, move_number,
      '{"divisionCode":"SP001","merchGroup01":"V","nonInventoryItem":"N"}');
  insert into plm.designflow_item as t (legacy_item_id, legacy_item_number, match_disposition)
    values (7091001, fill_number, 'unmatched_number') returning to_jsonb(t) into fill_before;
  insert into plm.designflow_item as t (legacy_item_id, legacy_item_number, match_disposition, canonical_item_id)
    values (7091002, move_number, 'eligible', old_item) returning to_jsonb(t) into move_before;
  plan := jsonb_build_array(jsonb_build_object('legacy_item_id',7091001,'to_item_id',fill),
    jsonb_build_object('legacy_item_id',7091002,'from_item_id',old_item,'to_item_id',destination));

  insert into plm.item_merch_group (item_id, slot_number, legacy_code, resolution)
    values (old_item, 5, 'TEST', 'code_only');
  insert into plm.item_custom_value (item_id, slot_kind, slot_number, text_value)
    values (old_item, 'freeform', 1, 'example');
  insert into plm.item_price (item_id, price_level, amount) values (old_item, 'A', 15);

  -- Each failing subtransaction also removes its temporary disqualifier.
  begin
    insert into plm.designflow_item (legacy_item_id, canonical_item_id, match_disposition)
      values (7091003, destination, 'eligible');
    perform plm.designflow_relink_items(run, plan);
    raise exception 'accepted an already claimed destination';
  exception when raise_exception then
    get stacked diagnostics refusal = pg_exception_hint;
    if refusal is distinct from 'ITEM_RELINK_REFUSED' then raise; end if;
  end;
  begin
    insert into plm.item (source_system, source_id, item_number) values ('coldlion', run::text, fill_number);
    perform plm.designflow_relink_items(run, plan);
    raise exception 'accepted an ambiguous first match';
  exception when raise_exception then
    get stacked diagnostics refusal = pg_exception_hint;
    if refusal is distinct from 'ITEM_RELINK_REFUSED' then raise; end if;
  end;
  begin
    update plm.item set raw = raw || '{"merchGroup01":"A"}'::jsonb where id = destination;
    perform plm.designflow_relink_items(run, plan);
    raise exception 'accepted a division inconsistent with the product type';
  exception when raise_exception then
    get stacked diagnostics refusal = pg_exception_hint;
    if refusal is distinct from 'ITEM_RELINK_REFUSED' then raise; end if;
  end;
  begin
    insert into app.file_object (id, source_system, source_table, source_id)
      values (attachment_file, 'contract-fixture', 'test', attachment_file::text);
    insert into plm.licensing_attachment (item_id, file_object_id, source_reference, position)
      values (old_item, attachment_file, 'itemAttachment:7091', 1);
    perform plm.designflow_relink_items(run, plan);
    raise exception 'accepted a source with a licensing attachment';
  exception when raise_exception then
    if sqlerrm <> 'designflow_relink_items: an old item carries licensing attachments' then raise; end if;
  end;

  if plm.designflow_relink_items(run, plan) is distinct from array[7091001,7091002] then
    raise exception 'relink returned the wrong items';
  end if;
  if not exists (select from plm.designflow_item where legacy_item_id = 7091001
        and canonical_item_id = fill and match_disposition = 'eligible')
     or not exists (select from plm.designflow_item where legacy_item_id = 7091002
        and canonical_item_id = destination and match_disposition = 'eligible') then
    raise exception 'relink did not set both canonical links';
  end if;
  if not exists (select from plm.designflow_relink_log where run_id = run and legacy_item_id = 7091001
        and rule = 'first_unique_match' and before_row = fill_before)
     or not exists (select from plm.designflow_relink_log where run_id = run and legacy_item_id = 7091002
        and rule = 'product_type_division' and before_row = move_before) then
    raise exception 'relink recorded incorrect before-images';
  end if;
  if not exists (select from plm.item_merch_group where item_id = destination and legacy_code = 'TEST')
     or not exists (select from plm.item_custom_value where item_id = destination and text_value = 'example')
     or not exists (select from plm.item_price where item_id = destination and amount = 15) then
    raise exception 'relink lost copied child data';
  end if;

  begin
    update plm.designflow_item set canonical_item_id = null where legacy_item_id = 7091001;
    perform plm.designflow_relink_items_rollback(run);
    raise exception 'rollback accepted a superseded link';
  exception when raise_exception then
    get stacked diagnostics refusal = pg_exception_hint;
    if refusal is distinct from 'ITEM_RECONCILE_ROLLBACK_SUPERSEDED' then raise; end if;
  end;
  if plm.designflow_relink_items_rollback(run) is distinct from array[7091001,7091002] then
    raise exception 'rollback returned the wrong items';
  end if;
  if not exists (select from plm.designflow_item t where to_jsonb(t) = fill_before)
     or not exists (select from plm.designflow_item t where to_jsonb(t) = move_before)
     or not exists (select from plm.item_merch_group where item_id = old_item and legacy_code = 'TEST')
     or not exists (select from plm.item_custom_value where item_id = old_item and text_value = 'example')
     or not exists (select from plm.item_price where item_id = old_item and amount = 15) then
    raise exception 'rollback did not restore the original items and children';
  end if;
  if plm.designflow_relink_items_rollback(run) is distinct from '{}'::integer[] then
    raise exception 'repeated rollback was not empty';
  end if;
  delete from plm.designflow_item where legacy_item_id = 7091001;
  if not exists (select from plm.designflow_relink_log where run_id = run
        and legacy_item_id = 7091001 and rolled_back_at is not null and before_row = fill_before) then
    raise exception 'retiring an unlinked copy erased its relink history';
  end if;
end
$test$;
