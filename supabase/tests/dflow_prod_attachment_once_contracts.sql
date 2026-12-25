-- Contracts for the DesignFlow repeat clean-up and the attachment rule (popcre/shared-db#8170).
begin;

do $contracts$
declare
  v_def text;
  v_id integer;
  v_n integer;
  v_item constant integer := -8170;
begin
  select pg_get_indexdef(i.indexrelid) into v_def
    from pg_index i
   where i.indexrelid = to_regclass('dflow_prod."itemAttachment_one_file_once_uidx"')
     and i.indisunique and i.indisvalid and i.indisready;
  if v_def is null or substring(v_def from ' (ON .*)$') is distinct from
     'ON dflow_prod."itemAttachment" USING btree (item_num_id_fk, attachment_display_name, attachment_link, "companyCode_name", comment_id) NULLS NOT DISTINCT' then
    raise exception 'FAILED: attachment rule is missing or wrong: %', v_def;
  end if;
  raise notice 'PASSED: attachment rule exists, is unique and valid';

  insert into dflow_prod."itemAttachment"
    (attachment_type, attachment_display_name, attachment_link, item_num_id_fk, "item_attachment_resourceId")
  values ('png', 'Image', 'https://example.test/a.png', v_item, null);

  begin
    insert into dflow_prod."itemAttachment"
      (attachment_type, attachment_display_name, attachment_link, item_num_id_fk, "item_attachment_resourceId")
    values ('png', 'Image', 'https://example.test/a.png', v_item, null);
    raise exception 'FAILED: null resource id does not allow repeats';
  exception when unique_violation then
    raise notice 'PASSED: null resource id does not allow repeats';
  end;

  insert into dflow_prod."itemAttachment"
    (attachment_type, attachment_display_name, attachment_link, item_num_id_fk)
  values ('png', 'Image', 'https://example.test/a.png', v_item)
  on conflict do nothing
  returning item_attachment_id into v_id;
  if v_id is not null then
    raise exception 'FAILED: an insert that ignores conflicts added a repeat';
  end if;
  raise notice 'PASSED: an insert that ignores conflicts adds nothing';

  -- Exact text is the rule: another file, name, company or comment is another attachment.
  insert into dflow_prod."itemAttachment"
    (attachment_type, attachment_display_name, attachment_link, item_num_id_fk, "companyCode_name", comment_id)
  values ('png', 'Image', 'https://example.test/b.png', v_item, null, null),
         ('png', 'image', 'https://example.test/a.png', v_item, null, null),
         ('png', 'Image ', 'https://example.test/a.png', v_item, null, null),
         ('png', 'Image', 'https://example.test/a.png', v_item, '1', null),
         ('png', 'Image', 'https://example.test/a.png', v_item, null, 1);
  select count(*) into v_n from dflow_prod."itemAttachment" where item_num_id_fk = v_item;
  if v_n <> 6 then
    raise exception 'FAILED: attachment key follows the agreed rule: % rows', v_n;
  end if;
  raise notice 'PASSED: attachment key follows the agreed rule';

  -- A factory may quote one item twice (rfq-pricing.md, "Duplicate factory rule").
  insert into dflow_prod."RFQVendor" ("RFQitem_id_fk", vendor_id_fk, "RFQVendor_amount")
  values (v_item, v_item, '1.00'), (v_item, v_item, '2.00');
  raise notice 'PASSED: a factory can hold two quotes on one item';

  if to_regclass('archive."itemAttachment_repeats_8170"') is null
     or to_regclass('archive."RFQVendor_repeats_8170"') is null then
    raise exception 'FAILED: the removed rows have no archive copy';
  end if;
  if has_table_privilege('authenticated', 'archive."RFQVendor_repeats_8170"', 'select')
     or has_table_privilege('anon', 'archive."RFQVendor_repeats_8170"', 'select') then
    raise exception 'FAILED: application logins can read the archived quotes';
  end if;
  raise notice 'PASSED: removed rows are kept and closed to applications';
end
$contracts$;

rollback;
