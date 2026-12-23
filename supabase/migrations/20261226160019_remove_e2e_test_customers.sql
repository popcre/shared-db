-- DATA ONLY, no structure, permission, policy or trigger change. Work: popcre/designflow-data-syncing#356.
-- Deletes three test companies made by the CRM end-to-end test on 2026-11-06 (web addresses end in ".test") and
-- their two test opportunities. Their crm.customer_ext and dflow_prod.customer_number rows go by cascade.
-- Owner approval: Albert Hazan, chat, 2026-12-23, 1:47 PM EST, "yes, delete them", to the question naming the
-- three companies and their two test opportunities.
-- Guards, before the first delete: the eleven rows equal the saved copy, by fingerprint; nothing else points at one.
-- A database that never held them is skipped with a NOTICE; one that holds only part, or changed rows, refuses.
-- Rollback: the previous values are in app.db_data_admin_audit_event (action 'delete_saved_for_reversal') and in
-- Dropbox ai/backups-e2e-test-customers-20261223. Reinsert core.customer, then crm.customer_ext,
-- dflow_prod.customer_number (the allocation trigger issues a new number first) and crm.opportunity.

set lock_timeout = '5s';
set statement_timeout = '60s';

do $e2e$
declare
  v_customers constant uuid[] := array[
    '35d695b5-8500-4c60-a6a7-11e30318af40', '79ae63f5-3e03-4fc8-97d9-ee9a2231270d',
    '9be82e4e-e680-4213-a71b-27e0280ff200']::uuid[];
  v_opportunities constant uuid[] := array[
    '217f1aa0-2775-470b-93ad-376299c42b7a', '2b33df77-1b58-4dc8-b19b-7823affb5296']::uuid[];
  v_rows jsonb;
  v_n bigint;
  v_total bigint;
  r record;
begin
  if to_regclass('core.customer') is null or to_regclass('crm.opportunity') is null
     or to_regclass('crm.customer_ext') is null or to_regclass('dflow_prod.customer_number') is null then
    raise notice 'E2E test customers: tables absent; nothing to do';
    return;
  end if;
  if not exists (select from core.customer t where t.id = any (v_customers))
     and not exists (select from crm.opportunity t where t.id = any (v_opportunities)) then
    raise notice 'E2E test customers: this database never held them; skipped';
    return;
  end if;

  -- The fingerprint covers timestamps as text. Holding the parent rows keeps new child rows out.
  perform set_config('TimeZone', 'America/New_York', true);
  perform 1 from core.customer t where t.id = any (v_customers) for update;
  perform 1 from crm.opportunity t where t.id = any (v_opportunities) for update;

  select jsonb_build_object(
    'core.customer', (select jsonb_agg(to_jsonb(t) order by t.id) from core.customer t where t.id = any (v_customers)),
    'crm.customer_ext', (select jsonb_agg(to_jsonb(t) order by t.customer_id) from crm.customer_ext t where t.customer_id = any (v_customers)),
    'dflow_prod.customer_number', (select jsonb_agg(to_jsonb(t) order by t.customers_id) from dflow_prod.customer_number t where t.customer_id = any (v_customers)),
    'crm.opportunity', (select jsonb_agg(to_jsonb(t) order by t.id) from crm.opportunity t where t.company_id = any (v_customers) or t.id = any (v_opportunities)))
    into v_rows;
  if md5(v_rows::text) is distinct from '99729eb83ab65a6808fd5450e7c4e5d2' then
    raise exception 'E2E test customers: the rows differ from the saved copy; refusing';
  end if;

  -- Every declared link to a row that would go, except from the rows that go with it. Covers tables added later.
  for r in select k.conrelid::regclass::text tab, a.attname col, k.confrelid = 'core.customer'::regclass is_customer
             from pg_catalog.pg_constraint k
             join pg_catalog.pg_attribute a on a.attrelid = k.conrelid and a.attnum = k.conkey[1]
            where k.contype = 'f' and k.confrelid in ('core.customer'::regclass, 'crm.opportunity'::regclass)
              and k.conrelid not in ('crm.customer_ext'::regclass, 'dflow_prod.customer_number'::regclass, 'crm.opportunity'::regclass) loop
    execute format('select count(*) from %s t where t.%I = any ($1)', r.tab, r.col)
      into v_n using case when r.is_customer then v_customers else v_opportunities end;
    if v_n <> 0 then raise exception 'E2E test customers: % rows in % still point at one; refusing', v_n, r.tab; end if;
  end loop;

  select count(*) into v_total from core.customer;

  insert into app.db_data_admin_audit_event (operation_id, entity_type, entity_id, action, old_snapshot, reason, succeeded)
  values (gen_random_uuid(), 'customer', v_customers[1], 'delete_saved_for_reversal', v_rows,
          'designflow-data-syncing#356: three E2E test companies deleted (owner approval 2026-12-23)', true);

  delete from crm.opportunity t where t.id = any (v_opportunities);
  get diagnostics v_n = row_count;
  if v_n <> 2 then raise exception 'E2E test customers: % opportunities deleted, expected 2', v_n; end if;

  -- crm.customer_ext and dflow_prod.customer_number follow; keep_used refuses a number that is in use.
  delete from core.customer t where t.id = any (v_customers);
  get diagnostics v_n = row_count;
  if v_n <> 3 then raise exception 'E2E test customers: % companies deleted, expected 3', v_n; end if;

  if (select count(*) from core.customer) <> v_total - 3
     or exists (select from crm.customer_ext t where t.customer_id = any (v_customers))
     or exists (select from dflow_prod.customer_number t where t.customer_id = any (v_customers)) then
    raise exception 'E2E test customers: the result is not exactly three companies fewer';
  end if;
  raise notice 'E2E test customers: 3 companies and 2 opportunities deleted';
end $e2e$;
