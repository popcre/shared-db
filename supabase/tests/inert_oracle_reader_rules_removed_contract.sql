-- #8171: contract for migration 20261226233948. CI builds these tables after the migrations,
-- so the rules and read permissions are set up here and the migration is replayed. CI wraps
-- this file in begin/rollback. A table missing from the target is skipped.

create temp table inert_8171 (tbl text primary key, cols text[]) on commit drop;
insert into inert_8171 values
  ('dflow_prod."ProdOrderDetail"', array['itemNo', 'prodOrderNo']),
  ('dflow_prod."ProdOrderHeader"', array['prodOrderNo', 'vendorCode']),
  ('dflow_prod."RFQItem"', null),
  ('dflow_prod."RFQVendor"', null),
  ('dflow_prod."itemHeader"', array['item_id_pk', 'item_num_id', 'created_time_date', 'ref_num',
    'lic_licensorcode', 'item_descr_name', 'udf_merchgroup01_id', 'udf_merchgroup02_id', 'lic_vendor_sent_date']),
  ('dflow_prod."licensingFeedbackReply"', array['id', 'licensing_status_id_fk']),
  ('dflow_prod."licensingMilestone"', array['id', 'itemheader_id_fk', 'stage', 'milestone_date']),
  ('dflow_prod."licensingStatus"', array['id', 'status', 'date', 'from', 'package', 'itemheader_id_fk']),
  ('dflow_prod."merchGroup"', array['mg_id', 'mg_desc', 'mgCategory']),
  ('dflow_prod.prod_order_milestone_schedule', null),
  ('plm."RFQItem"', null),
  ('plm."RFQVendor"', null);
delete from inert_8171 where to_regclass(tbl) is null;

-- The state production had before this migration.
do $setup$
declare
  r record;
begin
  grant usage on schema dflow_prod, plm to oracle_directory_reader;
  for r in select * from inert_8171 loop
    if (select relrowsecurity from pg_class where oid = r.tbl::regclass) then
      raise exception '% has row security on, unlike production', r.tbl;
    end if;
    execute format('grant select %s on %s to oracle_directory_reader',
      coalesce('(' || (select string_agg(quote_ident(c), ', ') from unnest(r.cols) c) || ')', ''), r.tbl);
    execute format('drop policy if exists oracle_directory_reader_read on %s', r.tbl);
    execute format('create policy oracle_directory_reader_read on %s for select to oracle_directory_reader using (true)', r.tbl);
  end loop;
end
$setup$;

-- Every right on these tables: the table's own list and each column's.
create temp table inert_8171_rights on commit drop as
select t.tbl, a.attname::text as col, coalesce(a.attacl, '{}')::text as rights
  from inert_8171 t join pg_attribute a on a.attrelid = t.tbl::regclass and a.attnum > 0
union all
select t.tbl, '', coalesce(c.relacl, '{}')::text
  from inert_8171 t join pg_class c on c.oid = t.tbl::regclass;

-- migration refuses when row security is on
savepoint before_refusal;
alter table dflow_prod."RFQVendor" enable row level security;
\set ON_ERROR_STOP 0
\ir ../migrations/20261226233948_drop_inert_oracle_reader_rules.sql
\set refused :ERROR
\set refusal :LAST_ERROR_MESSAGE
rollback to savepoint before_refusal;
\set ON_ERROR_STOP 1
select (:'refused' = 'true' and :'refusal' like '%row security is on%RFQVendor%') as refused_ok \gset
\if :refused_ok
  \echo PASSED: migration refuses when row security is on
\else
  do $$ begin raise exception 'FAILED: migration refuses when row security is on'; end $$;
\endif

\ir ../migrations/20261226233948_drop_inert_oracle_reader_rules.sql

do $contract$
declare
  r record;
  v_bad text;
begin
  select string_agg(t.tbl, ', ') into v_bad
    from inert_8171 t
   where exists (select 1 from pg_policy p where p.polrelid = t.tbl::regclass);
  if v_bad is not null then
    raise exception 'FAILED: the rules are gone: still on %', v_bad;
  end if;

  select string_agg(b.tbl || ' ' || b.col, ', ') into v_bad
    from inert_8171_rights b
    join pg_class c on c.oid = b.tbl::regclass
    left join pg_attribute a on a.attrelid = c.oid and a.attname = b.col
   where b.rights is distinct from case when b.col = '' then coalesce(c.relacl, '{}')::text
                                        else coalesce(a.attacl, '{}')::text end;
  if v_bad is not null then
    raise exception 'FAILED: every login keeps exactly its rights: changed on %', v_bad;
  end if;

  for r in select t.tbl, x.role from inert_8171 t cross join (values ('anon'), ('authenticated')) x(role)
            where t.tbl like 'dflow_prod.%' loop
    if has_schema_privilege(r.role, 'dflow_prod', 'USAGE')
       and has_any_column_privilege(r.role, r.tbl, 'SELECT,INSERT,UPDATE') then
      raise exception 'FAILED: dflow tables stay closed to API roles: % reaches %', r.role, r.tbl;
    end if;
  end loop;

  -- A real read as the login, not only a permission lookup. The membership is rolled back.
  execute format('grant oracle_directory_reader to %I', current_user);
  for r in select tbl, coalesce((select string_agg(quote_ident(c), ', ') from unnest(cols) c), '*') as cols
             from inert_8171 loop
    set local role oracle_directory_reader;
    execute format('select %s from %s limit 1', r.cols, r.tbl);
    reset role;
  end loop;
  raise notice 'PASSED: rules gone, rights identical, API roles closed, Oracle reads its tables';
end
$contract$;
