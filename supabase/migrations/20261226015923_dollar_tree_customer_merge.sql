-- #7835 E1: merge the three Dollar Tree duplicates into Dollar Tree Stores
-- (owner approval 2026-12-18). Every loser row and every row that refers to it
-- is saved to app.db_data_admin_audit_event in this same transaction.
--
-- Reversal: audit action 'merge_saved_for_reversal', reason starting '#7835 E1';
-- old_snapshot holds the customer row and its referring rows per table.
--
-- APPLIED DOES NOT MEAN MERGED. If the referring-row counts differ from the
-- reviewed snapshot, nothing is merged and one audit row with action
-- 'merge_declined' records the expected and actual counts. It deliberately does
-- not fail: a failed migration would stop every other production promotion.

set lock_timeout = '5s';
set statement_timeout = '120s';

do $merge$
declare
  c_survivor constant uuid := '54fab1c0-1846-43be-a18e-ed02f07f0351';
  c_losers constant uuid[] := array['cbfd892d-37ac-41f5-960c-bd300d51078f',
    'fa4a2bb9-bce7-4a00-a16d-b4b18a1c1f8d', '06e90fa3-f820-4d0f-9884-07c8fb4ee8c8']::uuid[];
  c_expected constant jsonb := jsonb_build_object(
    'core.company_source_ref|company_id', 4, 'core.customer_alias|customer_id', 1,
    'dflow_prod.customer_number|customer_id', 1, 'plm.customer_import|company_id', 1,
    'plm.erp_customer|customer_id', 3, 'plm.style_tracker_item_bridge|company_id', 37,
    'public.assets|customer_id', 7);
  v_found integer;
  v_actual jsonb := '{}';
  v_refs jsonb;
  v_rows jsonb;
  v_count bigint;
  v_operation uuid := gen_random_uuid();
  v_loser uuid;
  r record;
begin
  select count(*) into v_found from core.customer where id = any (c_losers);
  if v_found = 0 then
    raise notice '#7835 E1: no Dollar Tree duplicate in this database';
    return;
  end if;
  perform 1 from core.customer where id = any (c_losers || c_survivor) order by id for update;

  for r in
    select distinct n.nspname, cl.relname, a.attname
      from pg_constraint c
      join pg_class cl on cl.oid = c.conrelid
      join pg_namespace n on n.oid = cl.relnamespace
      join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
     where c.contype = 'f' and c.confrelid = 'core.customer'::regclass
  loop
    execute format('select count(*) from %I.%I where %I = any ($1)', r.nspname, r.relname, r.attname)
      into v_count using c_losers;
    if v_count > 0 then
      v_actual := v_actual || jsonb_build_object(format('%s.%s|%s', r.nspname, r.relname, r.attname), v_count);
    end if;
  end loop;

  if v_found <> 3 or v_actual <> c_expected
     or not exists (select 1 from core.customer where id = c_survivor) then
    insert into app.db_data_admin_audit_event
      (operation_id, entity_type, entity_id, action, reason, succeeded, error_code, error_detail)
    values (v_operation, 'customer', c_survivor, 'merge_declined',
            '#7835 E1 Dollar Tree merge declined: counts differ from the reviewed snapshot', false,
            'snapshot_mismatch', jsonb_build_object('expected_duplicates', 3, 'actual_duplicates', v_found,
                                                    'expected_rows', c_expected, 'actual_rows', v_actual));
    raise warning '#7835 E1: NOT merged, counts differ from the reviewed snapshot (duplicates %, rows %)', v_found, v_actual;
    return;
  end if;

  foreach v_loser in array c_losers loop
    v_refs := '{}';
    for r in
      select distinct n.nspname, cl.relname, a.attname
        from pg_constraint c
        join pg_class cl on cl.oid = c.conrelid
        join pg_namespace n on n.oid = cl.relnamespace
        join pg_attribute a on a.attrelid = c.conrelid and a.attnum = c.conkey[1]
       where c.contype = 'f' and c.confrelid = 'core.customer'::regclass
    loop
      execute format('select jsonb_agg(to_jsonb(t)) from %I.%I t where t.%I = $1', r.nspname, r.relname, r.attname)
        into v_rows using v_loser;
      if v_rows is not null then
        v_refs := v_refs || jsonb_build_object(format('%s.%s|%s', r.nspname, r.relname, r.attname), v_rows);
      end if;
    end loop;
    insert into app.db_data_admin_audit_event
      (operation_id, operation_item_key, entity_type, entity_id, action, old_snapshot, reason,
       merge_survivor_id, merge_loser_id, succeeded)
    select v_operation, v_loser::text, 'customer', v_loser, 'merge_saved_for_reversal',
           jsonb_build_object('customer', to_jsonb(c), 'refs', v_refs),
           '#7835 E1 Dollar Tree merge (owner approval 2026-12-18)', c_survivor, v_loser, true
      from core.customer c where c.id = v_loser;
  end loop;

  foreach v_loser in array c_losers loop
    perform core.merge_customer(v_loser, c_survivor);
  end loop;

  if (select count(*) from app.db_data_admin_audit_event where operation_id = v_operation) <> 3
     or exists (select 1 from core.customer where id = any (c_losers)) then
    raise exception '#7835 E1: merge incomplete';
  end if;
end
$merge$;
