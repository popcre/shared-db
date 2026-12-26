-- #4253 / popcre/designflow-data-syncing#356 step 3B: contract for the
-- read-only dflow_prod."externalVendor" compatibility view over coldlion.vendor
-- plus archive-only historical rows from archive.external_vendor_dflow_prod_356.
-- All test rows are synthetic (zero real factory contact values).
begin;

do $test$
declare
  columns_sql constant text := '
    select array_agg(
      format(''%s %s'', attname, format_type(atttypid, atttypmod)) order by attnum
    )
    from pg_attribute
    where attrelid = $1 and attnum > 0 and not attisdropped';
  view_columns text[];
  archive_columns text[];
  v_view oid := 'dflow_prod."externalVendor"'::regclass;
  v_arch oid := 'archive.external_vendor_dflow_prod_356'::regclass;
  v_seq oid := 'archive.external_vendor_dflow_prod_356_id_seq'::regclass;
  v_base integer;
  v_f_existing uuid;
  v_f_stale uuid;
  v_f_arch uuid;
begin
  execute columns_sql into view_columns using v_view;
  execute columns_sql into archive_columns using v_arch;
  assert view_columns = archive_columns, 'dflow_prod."externalVendor" columns or types changed';
  assert array_length(view_columns, 1) = 30, 'dflow_prod."externalVendor" must keep 30 columns';
  assert pg_relation_is_updatable(v_view, false) = 0, 'dflow_prod."externalVendor" view permits writes';

  -- Exact reader table grants; no writes; no direct coldlion.vendor reads for apps or Oracle.
  assert has_table_privilege('designflow_prod_tracking_grants', v_view, 'SELECT');
  assert has_table_privilege('designflow_prod_item_master_grants', v_view, 'SELECT');
  assert has_table_privilege('designflow_prod_data_sync_grants', v_view, 'SELECT');
  assert has_table_privilege('tracking_query_reader', v_view, 'SELECT');
  assert has_table_privilege('ai_readonly_reader', v_view, 'SELECT');

  assert not has_table_privilege('designflow_prod_data_sync_grants', v_view, 'INSERT,UPDATE,DELETE,TRUNCATE');
  assert not has_table_privilege('designflow_prod_tracking_grants', v_view, 'INSERT,UPDATE,DELETE,TRUNCATE');
  assert not has_table_privilege('designflow_prod_item_master_grants', v_view, 'INSERT,UPDATE,DELETE,TRUNCATE');
  assert not has_table_privilege('tracking_query_reader', v_view, 'INSERT,UPDATE,DELETE,TRUNCATE');
  assert not has_table_privilege('ai_readonly_reader', v_view, 'INSERT,UPDATE,DELETE,TRUNCATE');

  assert has_column_privilege('designflow_prod_backend_grants', v_view, 'email', 'SELECT');
  assert has_column_privilege('designflow_prod_backend_grants', v_view, 'vendorCode', 'SELECT');
  assert not has_table_privilege('designflow_prod_backend_grants', v_view, 'SELECT');
  assert has_column_privilege('oracle_directory_reader', v_view, 'companyCode', 'SELECT');
  assert has_column_privilege('oracle_directory_reader', v_view, 'vendorCode', 'SELECT');
  assert has_column_privilege('oracle_directory_reader', v_view, 'vendorDesc', 'SELECT');
  assert not has_table_privilege('oracle_directory_reader', v_view, 'SELECT');

  assert not has_table_privilege('designflow_prod_tracking_grants', 'coldlion.vendor', 'SELECT');
  assert not has_table_privilege('designflow_prod_item_master_grants', 'coldlion.vendor', 'SELECT');
  assert not has_table_privilege('designflow_prod_data_sync_grants', 'coldlion.vendor', 'SELECT');
  assert not has_table_privilege('designflow_prod_backend_grants', 'coldlion.vendor', 'SELECT');
  assert not has_table_privilege('oracle_directory_reader', 'coldlion.vendor', 'SELECT');

  assert not has_table_privilege('designflow_prod_tracking_grants', v_arch, 'SELECT');
  assert not has_table_privilege('designflow_prod_item_master_grants', v_arch, 'SELECT');
  assert not has_table_privilege('designflow_prod_data_sync_grants', v_arch, 'SELECT');
  assert not has_table_privilege('designflow_prod_backend_grants', v_arch, 'SELECT');
  assert not has_table_privilege('oracle_directory_reader', v_arch, 'SELECT');
  assert not has_table_privilege('tracking_query_reader', v_arch, 'SELECT');
  assert has_table_privilege('ai_readonly_reader', v_arch, 'SELECT');
  assert not has_table_privilege('ai_readonly_reader', v_arch, 'INSERT,UPDATE,DELETE,TRUNCATE');

  assert not has_sequence_privilege('designflow_prod_data_sync_grants', v_seq, 'USAGE,SELECT,UPDATE');

  -- Synthetic data contract (zero real contact values).
  insert into archive.external_vendor_dflow_prod_356 (
    id, "companyCode", "vendorCode", "vendorDesc", address1, city, "phoneNo", email,
    "countryCode", active, "femaExpDate", "nbcExpDate", "modTime", "createdTime", "modUser"
  )
  overriding system value values
    (35601, 'EDGEHOME', 'TEST356-EXISTING', 'Old Desc', 'Old Addr', 'Old City', '999-999-9999',
     'old@example.invalid', 'ZZ', 'Y', '2025-01-01', '2025-02-02', '2025-01-01 00:00:00.000',
     '2025-01-01 00:00:00.000', 'old-user'),
    (35602, 'EDGEHOME', 'TEST356-ARCHONLY', 'Archive Only Factory', 'Legacy Addr', 'Legacy City',
     '111-111-1111', 'arch@example.invalid', 'CN', 'Y', '1900-01-01', '1900-01-01',
     '2024-01-01 00:00:00.000', '2024-01-01 00:00:00.000', 'legacy-user');

  -- Two succeeded /vendors runs only 10 minutes apart plus a newer failed run (#8534).
  insert into coldlion.sync_run (id, endpoint, company_code, status, requested_by, started_at, finished_at, error_message)
  values
    ('35600000-0000-4000-8000-000000000001', '/vendors', 'EDGEHOME', 'succeeded', '356-contract',
     now() - interval '11 minutes', now() - interval '10 minutes', null),
    ('35600000-0000-4000-8000-000000000002', '/vendors', 'EDGEHOME', 'succeeded', '356-contract',
     now() - interval '1 minute', now(), null),
    ('35600000-0000-4000-8000-000000000003', '/vendors', 'EDGEHOME', 'failed', '356-contract',
     now() + interval '30 seconds', now() + interval '1 minute', 'synthetic failed run');

  insert into coldlion.vendor (
    company_code, vendor_code, vendor_desc, city, country_code, active, email, phone_no,
    fema_exp_date, nbc_exp_date, mod_time, created_time,
    run_id, fetched_at, source_hash, first_seen_at, last_seen_at
  )
  values
    ('EDGEHOME', 'TEST356-EXISTING', 'New ColdLion Desc', 'Test City', 'CN', 'Y',
     'new@example.invalid', '000-000-0000', date '2027-06-30', null,
     timestamptz '2026-10-30 12:34:56.789+00', timestamptz '2026-10-01 01:02:03.456+00',
     '35600000-0000-4000-8000-000000000002', now(), repeat('1', 64), now(), now()),
    ('EDGEHOME', 'TEST356-NEW', 'New Inactive Vendor', null, 'IN', 'N',
     null, null, null, null,
     null, null,
     '35600000-0000-4000-8000-000000000002', now(), repeat('2', 64), now(), now()),
    ('OTHER', 'TEST356-NEW', 'Wrong Company', 'X', 'US', 'Y',
     'other@example.invalid', '222-222-2222', null, null,
     null, null,
     '35600000-0000-4000-8000-000000000002', now(), repeat('3', 64), now(), now()),
    ('EDGEHOME', 'TEST356-STALE', 'Stale ColdLion Vendor', 'Old', 'CN', 'Y',
     'stale@example.invalid', '333-333-3333', null, null,
     null, null,
     '35600000-0000-4000-8000-000000000001', now() - interval '10 minutes', repeat('4', 64),
     now() - interval '10 minutes', now() - interval '10 minutes');

  select coalesce(max(id), 0) + 2000 into v_base from dflow_prod."Factory";
  insert into dflow_prod."Factory" (id, factory_name) overriding system value values
    (v_base, 'ZZ 356 Existing'),
    (v_base + 1, 'ZZ 356 Stale'),
    (v_base + 2, 'ZZ 356 ArchOnly');
  insert into core.factory (name, code, status) values ('ZZ 356 Existing', 'ZZ356EX', 'active') returning id into v_f_existing;
  insert into core.factory (name, code, status) values ('ZZ 356 Stale', 'ZZ356ST', 'active') returning id into v_f_stale;
  insert into core.factory (name, code, status) values ('ZZ 356 ArchOnly', 'ZZ356AO', 'active') returning id into v_f_arch;
  insert into core.factory_source_ref (factory_id, source_system, source_table, source_id, confidence) values
    (v_f_existing, 'designflow_plm', 'Factory', v_base::text, 'verified'),
    (v_f_existing, 'coldlion', 'vendors', 'TEST356-EXISTING', 'verified'),
    (v_f_stale, 'designflow_plm', 'Factory', (v_base + 1)::text, 'verified'),
    (v_f_stale, 'coldlion', 'vendors', 'TEST356-STALE', 'verified'),
    (v_f_arch, 'designflow_plm', 'Factory', (v_base + 2)::text, 'verified'),
    (v_f_arch, 'coldlion', 'vendors', 'TEST356-ARCHONLY', 'verified');

  perform set_config('TimeZone', 'America/New_York', true);

  assert (
    select id = 35601
       and "companyCode" = 'EDGEHOME'
       and "vendorDesc" = 'New ColdLion Desc'
       and city = 'Test City'
       and "countryCode" = 'CN'
       and active = 'Y'
       and email = 'new@example.invalid'
       and "phoneNo" = '000-000-0000'
       and "femaExpDate" = '2027-06-30'
       and "nbcExpDate" = '1900-01-01'
       and "modTime" = '2026-10-30 12:34:56.789'
       and "createdTime" = '2026-10-01 01:02:03.456'
       and address1 is null and address2 is null and state is null and "zipCode" is null
       and "faxNo" is null and udf01 is null and udf02 is null and udf03 is null and udf04 is null
       and "udfDate01" is null and "udfDate02" is null and address3 is null
       and "payTermCode" is null and "glCode" is null and "separateCheck" is null
       and "modUser" is null and "createdUser" is null
    from dflow_prod."externalVendor"
    where "vendorCode" = 'TEST356-EXISTING'
  ), 'Existing vendor did not preserve positive ID, UTC timestamps, contact fields, or null declined fields';

  assert (
    select count(*) = 1
       and bool_and(id < 0 and active = 'N' and city = '' and email = '' and "phoneNo" = ''
                    and "femaExpDate" = '1900-01-01' and "nbcExpDate" = '1900-01-01'
                    and "modTime" = '' and "createdTime" = '')
    from dflow_prod."externalVendor"
    where "vendorCode" = 'TEST356-NEW'
  ), 'New vendor must get negative ID, stay visible when inactive, and exclude non-EDGEHOME company';

  assert (
    select count(*) = 1
       and bool_and(id = 35602 and active = 'N' and "vendorDesc" = 'Archive Only Factory'
                    and address1 = 'Legacy Addr' and "modUser" = 'legacy-user')
    from dflow_prod."externalVendor"
    where "vendorCode" = 'TEST356-ARCHONLY'
  ), 'Archive-only vendor row must remain readable with active = ''N'' even if archived as ''Y'' (#8528)';

  assert (
    select count(*) = 1 and bool_and(active = 'N')
    from dflow_prod."externalVendor"
    where "vendorCode" = 'TEST356-STALE'
  ), 'Vendor missing from latest succeeded snapshot (even 10 minutes later) must have active = ''N'' (#8534)';

  assert (
    select count(*) = 1 and bool_and(is_active)
    from dflow_prod.factory_vendor_code
    where factory_id = v_base
  ), 'Fresh active vendor in latest succeeded snapshot (despite newer failed run) must be active in factory_vendor_code (#8534)';

  assert (
    select count(*) = 1 and bool_and(not is_active)
    from dflow_prod.factory_vendor_code
    where factory_id = v_base + 1
  ), 'Vendor from prior snapshot 10 minutes earlier must be inactive in factory_vendor_code (#8534)';

  assert (
    select count(*) = 1 and bool_and(not is_active)
    from dflow_prod.factory_vendor_code
    where factory_id = v_base + 2
  ), 'Archive-only vendor must be inactive in factory_vendor_code (#8534)';

  -- Explicit removal test (#8528 / #8534): removing a vendor from ColdLion must NOT
  -- restore its archived active = 'Y' status in either view.
  delete from coldlion.vendor
  where company_code = 'EDGEHOME' and vendor_code = 'TEST356-EXISTING';

  assert (
    select count(*) = 1 and bool_and(id = 35601 and active = 'N')
    from dflow_prod."externalVendor"
    where "vendorCode" = 'TEST356-EXISTING'
  ), 'Vendor removed from ColdLion must stay inactive (''N'') rather than restoring archived ''Y'' (#8528)';

  assert (
    select count(*) = 1 and bool_and(not is_active)
    from dflow_prod.factory_vendor_code
    where factory_id = v_base
  ), 'Vendor removed from ColdLion must become inactive in factory_vendor_code (#8534)';

  -- Empty succeeded snapshot test (#8537): an empty succeeded /vendors run
  -- must still be selected as the latest snapshot, leaving no vendor active.
  insert into coldlion.sync_run (id, endpoint, company_code, status, requested_by, started_at, finished_at)
  values ('35600000-0000-4000-8000-000000000004', '/vendors', 'EDGEHOME', 'succeeded', '356-contract',
          now() + interval '2 minutes', now() + interval '3 minutes');

  assert (
    select count(*) = 0
    from dflow_prod."externalVendor"
    where "vendorCode" like 'TEST356-%' and active = 'Y'
  ), 'Empty succeeded snapshot must leave no TEST356 vendor active (#8537)';
end;
$test$;

rollback;
