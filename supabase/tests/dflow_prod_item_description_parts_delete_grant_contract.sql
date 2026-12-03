-- The caller wraps this fixture in a transaction and rolls it back.
create schema if not exists dflow_prod;
create table if not exists dflow_prod.item_description_parts (id bigint primary key);
do $$
begin
  if not exists (select 1 from pg_roles where rolname = 'designflow_prod_item_master_grants') then
    create role designflow_prod_item_master_grants;
  end if;
end $$;

-- Recreate the original grant even when the migration was already applied.
grant select, insert, update, delete on table dflow_prod.item_description_parts
  to designflow_prod_item_master_grants;

\i supabase/migrations/20261225160600_dflow_prod_item_description_parts_revoke_delete.sql

do $$
declare
  grants_role constant text := 'designflow_prod_item_master_grants';
  history_table constant text := 'dflow_prod.item_description_parts';
begin
  if has_table_privilege(grants_role, history_table, 'DELETE') then
    raise exception 'The item service can still delete item description parts';
  end if;
  if not (has_table_privilege(grants_role, history_table, 'SELECT')
          and has_table_privilege(grants_role, history_table, 'INSERT')
          and has_table_privilege(grants_role, history_table, 'UPDATE')) then
    raise exception 'The item service lost a privilege needed to save revisions';
  end if;
end $$;
