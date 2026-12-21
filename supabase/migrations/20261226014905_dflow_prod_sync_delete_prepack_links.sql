-- Claim #7929: the live nightly ColdLion copy (popcre-sync-prod) signs in as
-- designflow_prod_data_sync_runtime. It must remove prepack links it made itself
-- once ColdLion no longer lists the component (popcre/designflow-data-syncing#371),
-- but holds only SELECT, INSERT and UPDATE on the link table.
-- Grant DELETE on this one table. The grants role has one login member, that runtime.
-- The owner approved the corrections; the question put to him did not mention
-- this permission.
-- Rollback (forward fix): revoke delete on the table from the grants role.
-- Guarded: dflow_prod exists only where DesignFlow runs.
-- derived-from: none

do $g$
begin
  if exists (select 1 from pg_roles where rolname = 'designflow_prod_data_sync_grants')
     and to_regclass('dflow_prod.item_prod_order_detail_associations') is not null then
    grant delete on table dflow_prod.item_prod_order_detail_associations to designflow_prod_data_sync_grants;

    if not has_table_privilege('designflow_prod_data_sync_runtime', 'dflow_prod.item_prod_order_detail_associations', 'delete') then
      raise exception '#7929 post-check: data-sync runtime cannot delete stale prepack links';
    end if;
  end if;
end
$g$;
