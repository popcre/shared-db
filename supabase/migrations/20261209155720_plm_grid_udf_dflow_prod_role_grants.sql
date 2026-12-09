-- shared-db#4251 (parent #4248), Phase 3 first move group (#5737 groups A grid layouts,
-- B user-defined fields). Claim #7573, version 20261209155720.
--
-- Before DesignFlow production points these 12 tables at plm (per-table placement,
-- MULTI_SCHEMA_TABLES), its runtime roles need the same access to the plm copies that
-- they hold on the dflow_prod tables today (Uma's precondition 4 on #4251,
-- comment 7557108836). Read 2026-12-09: the plm copies grant only postgres and
-- ai_readonly_reader; their id sequences have no grants.
--
-- What it does: for each of the 12 tables, and for each id sequence behind an identity or
-- serial column of that table, copy every privilege a designflow_prod_*_grants role holds
-- on the dflow_prod object onto the matching plm object. Sequences are paired by column
-- (pg_get_serial_sequence), not by name, because some dflow_prod identity sequences kept
-- older names. Nothing else changes: no client role, no RLS change (RLS is off on both
-- copies), no rows, nothing on dflow_prod. All four grant roles already hold USAGE on plm.
--
-- Fail-closed: aborts if any of the 12 plm tables is missing, or if afterwards the four
-- grant roles' ACL on any plm object differs from the paired dflow_prod object.
-- Skipped with a NOTICE where dflow_prod is absent (CI shadow database).
-- Re-runnable (GRANT is idempotent).
-- Rollback: revoke all on the 12 plm tables and their id sequences from the four
-- designflow_prod_*_grants roles.

do $grant$
declare
  v_tables text[] := array['GridAccessLevel','GridChildrenLayout','GridChildrenLayoutOrder',
    'GridLayout','GridViewState','grid_cell_notes','UDFComponent','UDFElement',
    'UDFElementType','UDFGroup','UDFQuery','UDFTable'];
  v_roles text[] := array['designflow_prod_backend_grants','designflow_prod_item_master_grants',
    'designflow_prod_tracking_grants','designflow_prod_data_sync_grants'];
  v_missing text;
  v_diff text;
  v_n int := 0;
  r record;
begin
  select string_agg(t, ', ') into v_missing
  from unnest(v_tables) t
  where to_regclass(format('plm.%I', t)) is null;
  if v_missing is not null then
    raise exception '#4251: plm tables missing: %', v_missing;
  end if;

  if to_regnamespace('dflow_prod') is null then
    raise notice '#4251: schema dflow_prod absent; nothing to mirror (CI shadow)';
    return;
  end if;

  create temporary table pg_temp.grid_udf_pairs (src regclass, dst regclass, kind text)
    on commit drop;

  insert into pg_temp.grid_udf_pairs
  select to_regclass(format('dflow_prod.%I', t)), to_regclass(format('plm.%I', t)), 'table'
  from unnest(v_tables) t
  where to_regclass(format('dflow_prod.%I', t)) is not null;

  insert into pg_temp.grid_udf_pairs
  select s.src_seq::regclass, s.dst_seq::regclass, 'sequence'
  from (
    select pg_get_serial_sequence(format('dflow_prod.%I', a.table_name), a.column_name) src_seq,
           pg_get_serial_sequence(format('plm.%I', a.table_name), a.column_name) dst_seq
    from information_schema.columns a
    where a.table_schema = 'dflow_prod' and a.table_name = any (v_tables)
  ) s
  where s.src_seq is not null;

  if exists (select 1 from pg_temp.grid_udf_pairs where dst is null) then
    raise exception '#4251: a dflow_prod id sequence has no plm counterpart';
  end if;

  for r in
    select p.dst, p.kind, a.privilege_type, g.rolname
    from pg_temp.grid_udf_pairs p
    join pg_class c on c.oid = p.src
    cross join lateral aclexplode(c.relacl) a
    join pg_roles g on g.oid = a.grantee
    where g.rolname = any (v_roles)
  loop
    execute format('grant %s on %s %s to %I', r.privilege_type, r.kind, r.dst, r.rolname);
    v_n := v_n + 1;
  end loop;

  with acl as (
    select p.src as pair, 'src' side, g.rolname, a.privilege_type
    from pg_temp.grid_udf_pairs p join pg_class c on c.oid = p.src
    cross join lateral aclexplode(c.relacl) a join pg_roles g on g.oid = a.grantee
    where g.rolname = any (v_roles)
    union all
    select p.src, 'dst', g.rolname, a.privilege_type
    from pg_temp.grid_udf_pairs p join pg_class c on c.oid = p.dst
    cross join lateral aclexplode(c.relacl) a join pg_roles g on g.oid = a.grantee
    where g.rolname = any (v_roles)
  )
  select string_agg(format('%s:%s:%s', coalesce(s.pair, d.pair), coalesce(s.rolname, d.rolname),
                           coalesce(s.privilege_type, d.privilege_type)), ', ')
  into v_diff
  from (select * from acl where side = 'src') s
  full join (select * from acl where side = 'dst') d
    on d.pair = s.pair and d.rolname = s.rolname and d.privilege_type = s.privilege_type
  where s.pair is null or d.pair is null;
  if v_diff is not null then
    raise exception '#4251: plm ACL differs from dflow_prod after mirroring: %', v_diff;
  end if;

  raise notice '#4251: mirrored % privileges onto plm', v_n;
end
$grant$;
