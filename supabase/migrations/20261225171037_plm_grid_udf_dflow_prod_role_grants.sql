-- shared-db#4251 (parent #4248), Phase 3 first move group (#5737 groups A grid layouts,
-- B user-defined fields). Claim #7573, version 20261225171037.
--
-- Before DesignFlow production points these 12 tables at plm (per-table placement,
-- MULTI_SCHEMA_TABLES), its runtime roles need the same access to the plm copies that
-- they hold on the dflow_prod tables today (Uma's precondition 4 on #4251,
-- comment 7557108836). Read 2026-12-09: the plm copies grant only postgres and
-- ai_readonly_reader; their id sequences have no grants.
--
-- What it does: gives each designflow_prod_*_grants role exactly the privileges it holds
-- on the dflow_prod table today (matrix read from production 2026-12-09), on the same-name
-- plm table, plus USAGE on the plm id sequences where it holds USAGE on the dflow_prod ones.
-- Sequences are paired by column (pg_get_serial_sequence), not by name, because two
-- identity sequences kept older names (GridAccessLevel -> RFQCustomLayout_..._id_seq,
-- GridLayout -> RFQLayout_id_seq). Static statements only. Nothing else changes: no client
-- role, no RLS change (RLS is off on both copies), no rows, nothing on dflow_prod.
-- All four grant roles already hold USAGE on plm.
--
-- Fail-closed: where dflow_prod exists, aborts if afterwards the four grant roles' ACL on
-- any plm table or paired id sequence differs from dflow_prod (so a production grant that
-- changed since the read cannot slip through). Re-runnable (GRANT is idempotent).
-- Rollback: revoke all on the 12 plm tables and their id sequences from the four
-- designflow_prod_*_grants roles.

grant select, insert, update on table plm."GridAccessLevel" to designflow_prod_backend_grants;
grant select on table plm."GridAccessLevel" to designflow_prod_item_master_grants, designflow_prod_tracking_grants;

grant select, insert on table plm."GridChildrenLayout" to designflow_prod_backend_grants;

grant select, insert, update on table plm."GridChildrenLayoutOrder" to designflow_prod_backend_grants;

grant select, insert, update on table plm."GridLayout" to designflow_prod_backend_grants;
grant select on table plm."GridLayout" to designflow_prod_item_master_grants, designflow_prod_tracking_grants;

grant select, insert, update on table plm."GridViewState" to designflow_prod_backend_grants;

grant select, insert, update, delete on table plm.grid_cell_notes
  to designflow_prod_backend_grants, designflow_prod_item_master_grants, designflow_prod_tracking_grants;

grant select on table plm."UDFComponent", plm."UDFElement", plm."UDFElementType", plm."UDFGroup"
  to designflow_prod_backend_grants;

grant select on table plm."UDFTable"
  to designflow_prod_backend_grants, designflow_prod_tracking_grants, designflow_prod_data_sync_grants;

-- plm."UDFQuery": no grant role holds anything on dflow_prod."UDFQuery"; none here either.

grant usage on sequence plm."GridChildrenLayout_id_seq", plm."GridChildrenLayoutOrder_id_seq",
  plm."GridViewState_id_seq", plm."RFQCustomLayout_RFQCustomLayout_id_seq", plm."RFQLayout_id_seq"
  to designflow_prod_backend_grants;

do $parity$
declare
  v_tables text[] := array['GridAccessLevel','GridChildrenLayout','GridChildrenLayoutOrder',
    'GridLayout','GridViewState','grid_cell_notes','UDFComponent','UDFElement',
    'UDFElementType','UDFGroup','UDFQuery','UDFTable'];
  v_roles text[] := array['designflow_prod_backend_grants','designflow_prod_item_master_grants',
    'designflow_prod_tracking_grants','designflow_prod_data_sync_grants'];
  v_diff text;
begin
  if to_regnamespace('dflow_prod') is null then
    raise notice '#4251: dflow_prod absent; parity with dflow_prod not checked (CI shadow)';
    return;
  end if;

  with pairs as (
    select to_regclass(format('dflow_prod.%I', t)) src, to_regclass(format('plm.%I', t)) dst
    from unnest(v_tables) t
    union all
    select pg_get_serial_sequence(format('dflow_prod.%I', c.table_name), c.column_name)::regclass,
           pg_get_serial_sequence(format('plm.%I', c.table_name), c.column_name)::regclass
    from information_schema.columns c
    where c.table_schema = 'dflow_prod' and c.table_name = any (v_tables)
      and pg_get_serial_sequence(format('dflow_prod.%I', c.table_name), c.column_name) is not null
  ), acl as (
    select p.src pair, 'src' side, g.rolname, a.privilege_type
    from pairs p join pg_class c on c.oid = p.src cross join lateral aclexplode(c.relacl) a
    join pg_roles g on g.oid = a.grantee where g.rolname = any (v_roles)
    union all
    select p.src, 'dst', g.rolname, a.privilege_type
    from pairs p join pg_class c on c.oid = p.dst cross join lateral aclexplode(c.relacl) a
    join pg_roles g on g.oid = a.grantee where g.rolname = any (v_roles)
  )
  select string_agg(format('%s:%s:%s:%s', coalesce(s.pair, d.pair),
                           case when s.pair is null then 'only-plm' else 'only-dflow_prod' end,
                           coalesce(s.rolname, d.rolname), coalesce(s.privilege_type, d.privilege_type)), ', ')
  into v_diff
  from (select * from acl where side = 'src') s
  full join (select * from acl where side = 'dst') d
    on d.pair = s.pair and d.rolname = s.rolname and d.privilege_type = s.privilege_type
  where s.pair is null or d.pair is null;
  if v_diff is not null then
    raise exception '#4251: plm ACL differs from dflow_prod: %', v_diff;
  end if;
  if exists (select 1 from (select pg_get_serial_sequence(format('dflow_prod.%I', c.table_name), c.column_name) s,
                                   pg_get_serial_sequence(format('plm.%I', c.table_name), c.column_name) d
                            from information_schema.columns c
                            where c.table_schema = 'dflow_prod' and c.table_name = any (v_tables)) x
             where x.s is not null and x.d is null) then
    raise exception '#4251: a dflow_prod id sequence has no plm counterpart';
  end if;
end
$parity$;
