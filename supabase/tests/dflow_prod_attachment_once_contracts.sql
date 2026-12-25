-- Contracts for the DesignFlow attachment rule (popcre/shared-db#8170).
begin;

do $contracts$
declare
  v_def text;
  v_id integer;
  v_n integer;
  v_item constant integer := -8170;
  v_new constant integer := 2000000000;  -- after the boundary, whatever the sequence says
begin
  select pg_get_indexdef(i.indexrelid) into v_def
    from pg_index i
   where i.indexrelid = to_regclass('dflow_prod."itemAttachment_one_file_once_uidx"')
     and i.indisunique and i.indisvalid and i.indisready;
  if v_def is null or substring(v_def from ' (ON .*)$') is distinct from
     'ON dflow_prod."itemAttachment" USING btree (item_num_id_fk, attachment_display_name, attachment_link, "companyCode_name", comment_id) NULLS NOT DISTINCT WHERE (item_attachment_id > 17012)' then
    raise exception 'FAILED: attachment rule is missing or wrong: %', v_def;
  end if;
  raise notice 'PASSED: attachment rule exists, is unique and valid';

  insert into dflow_prod."itemAttachment"
    (item_attachment_id, attachment_type, attachment_display_name, attachment_link, item_num_id_fk, "item_attachment_resourceId")
  overriding system value
  values (v_new, 'png', 'Image', 'https://example.test/a.png', v_item, null);

  begin
    insert into dflow_prod."itemAttachment"
      (item_attachment_id, attachment_type, attachment_display_name, attachment_link, item_num_id_fk, "item_attachment_resourceId")
    overriding system value
    values (v_new + 1, 'png', 'Image', 'https://example.test/a.png', v_item, null);
    raise exception 'FAILED: null resource id does not allow repeats';
  exception when unique_violation then
    raise notice 'PASSED: null resource id does not allow repeats';
  end;

  insert into dflow_prod."itemAttachment"
    (item_attachment_id, attachment_type, attachment_display_name, attachment_link, item_num_id_fk)
  overriding system value
  values (v_new + 1, 'png', 'Image', 'https://example.test/a.png', v_item)
  on conflict do nothing
  returning item_attachment_id into v_id;
  if v_id is not null then
    raise exception 'FAILED: an insert that ignores conflicts added a repeat';
  end if;
  raise notice 'PASSED: an insert that ignores conflicts adds nothing';

  -- Exact text is the rule: another file, name, company or comment is another attachment.
  insert into dflow_prod."itemAttachment"
    (item_attachment_id, attachment_type, attachment_display_name, attachment_link, item_num_id_fk, "companyCode_name", comment_id)
  overriding system value
  values (v_new + 1, 'png', 'Image', 'https://example.test/b.png', v_item, null, null),
         (v_new + 2, 'png', 'image', 'https://example.test/a.png', v_item, null, null),
         (v_new + 3, 'png', 'Image ', 'https://example.test/a.png', v_item, null, null),
         (v_new + 4, 'png', 'Image', 'https://example.test/a.png', v_item, '1', null),
         (v_new + 5, 'png', 'Image', 'https://example.test/a.png', v_item, null, 1);
  select count(*) into v_n from dflow_prod."itemAttachment" where item_num_id_fk = v_item;
  if v_n <> 6 then
    raise exception 'FAILED: attachment key follows the agreed rule: % rows', v_n;
  end if;
  raise notice 'PASSED: attachment key follows the agreed rule';

  -- Rows from before the rule are kept as they are.
  insert into dflow_prod."itemAttachment"
    (item_attachment_id, attachment_type, attachment_display_name, attachment_link, item_num_id_fk)
  overriding system value
  values (-8171, 'png', 'Image', 'https://example.test/old.png', v_item),
         (-8172, 'png', 'Image', 'https://example.test/old.png', v_item);
  raise notice 'PASSED: repeats from before the rule are left alone';

  -- A factory may quote one item twice (rfq-pricing.md, "Duplicate factory rule").
  insert into dflow_prod."RFQVendor" ("RFQitem_id_fk", vendor_id_fk, "RFQVendor_amount")
  values (v_item, v_item, '1.00'), (v_item, v_item, '2.00');
  raise notice 'PASSED: a factory can hold two quotes on one item';
end
$contracts$;

rollback;
