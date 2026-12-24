-- Contracts for 20261226164609_dflow_prod_lookup_indexes.sql (popcre/shared-db#8157).
-- Each index must exist, be valid, and have exactly the keys the service queries need; the two
-- ordered reads must also come back in index order, without a sort.
begin;

do $contracts$
declare
  c record;
  v_def text;
  v_ok boolean;
  v_line text;
  v_plan text;
begin
  for c in
    select * from (values
      ('user_notification unread index exists and is valid',
       'user_notification_unread_user_created_idx',
       'ON dflow_prod.user_notification USING btree (user_id_fk, created_date DESC, id DESC) WHERE (unread = true)'),
      ('itemAttachment item index exists and is valid',
       'itemAttachment_item_num_id_fk_idx',
       'ON dflow_prod."itemAttachment" USING btree (item_num_id_fk)'),
      ('licensingStatus header index exists and is valid',
       'licensingStatus_itemheader_id_fk_id_idx',
       'ON dflow_prod."licensingStatus" USING btree (itemheader_id_fk, id DESC)'),
      ('merchGroup type and code index exists and is valid',
       'merchGroup_type_division_code_idx',
       'ON dflow_prod."merchGroup" USING btree ("mgTypeCode", "divisionCode_fk", mg_code)'),
      ('itemDetail item index exists and is valid',
       'itemDetail_item_num_company_division_idx',
       'ON dflow_prod."itemDetail" USING btree (item_num_id, compan_code_fk, div_code_fk)')
    ) t(name, index_name, tail)
  loop
    -- Production's item identity columns are in no migration: a rebuilt database lacks them.
    if c.index_name = 'itemDetail_item_num_company_division_idx'
       and (select count(*) from information_schema.columns
             where table_schema = 'dflow_prod' and table_name = 'itemDetail'
               and column_name in ('item_num_id', 'compan_code_fk', 'div_code_fk')) < 3 then
      raise notice 'NOT APPLICABLE HERE: %: the table has no item identity columns', c.name;
      continue;
    end if;
    select pg_get_indexdef(i.indexrelid), i.indisvalid and i.indisready
      into v_def, v_ok
      from pg_index i
     where i.indexrelid = to_regclass(format('dflow_prod.%I', c.index_name));
    if v_def is null then
      raise exception 'FAILED: %: index is missing', c.name;
    end if;
    if not v_ok then
      raise exception 'FAILED: %: index is not valid and ready', c.name;
    end if;
    if substring(v_def from ' (ON .*)$') is distinct from c.tail then
      raise exception 'FAILED: %: wrong definition: %', c.name, v_def;
    end if;
    raise notice 'PASSED: %', c.name;
  end loop;

  perform set_config('enable_seqscan', 'off', true);
  perform set_config('enable_bitmapscan', 'off', true);
  for c in
    select * from (values
      ('newest unread notifications', 'user_notification_unread_user_created_idx',
       'select * from dflow_prod.user_notification where user_id_fk = -1 and unread = true order by created_date desc, id desc limit 20'),
      ('latest licensing status of one item', 'licensingStatus_itemheader_id_fk_id_idx',
       'select * from dflow_prod."licensingStatus" where itemheader_id_fk = -1 order by id desc limit 1')
    ) t(name, index_name, query)
  loop
    v_plan := '';
    for v_line in execute 'explain (costs off) ' || c.query loop
      v_plan := v_plan || v_line || E'\n';
    end loop;
    if position(c.index_name in v_plan) = 0 or position('Sort' in v_plan) > 0 then
      raise exception 'FAILED: %: not read in index order: %', c.name, v_plan;
    end if;
    raise notice 'PASSED: %', c.name;
  end loop;
end
$contracts$;

rollback;
