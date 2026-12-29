-- popcre/shared-db#8661 / popcre/designflow-backend#1220 (Task 7 Step 5):
-- Revoke six unused table/column write privileges held by the four DesignFlow
-- production runtime logins. All SELECT privileges and sequences are preserved.
-- derived-from: none
--
-- Audited read-only against each service's origin/main config/table-writes.js:
--   1. designflow_prod_backend_grants on dflow_prod."RFQStep": REVOKE UPDATE
--      (backend only reads RFQStep; workflow transitions run through SECURITY
--       DEFINER dflow_prod.record_item_workflow_action).
--   2. designflow_prod_backend_grants on dflow_prod.item_customer_selling:
--      REVOKE INSERT, UPDATE, DELETE (owned by designflow-item-master).
--   3. designflow_prod_backend_runtime on coldlion.merch_group_event_log:
--      REVOKE INSERT and UPDATE (processed_at, reason, rows_touched, status)
--      (owned by designflow-data-syncing, which holds its own grant).
--   4. designflow_prod_item_master_grants on dflow_prod."groups": REVOKE UPDATE
--      (item-master only calls findByPk).
--   5. designflow_prod_tracking_grants on dflow_prod."DesignTeamTime":
--      REVOKE UPDATE (retired in Phase 6 #130).
--   6. designflow_prod_tracking_grants on dflow_prod."LicensingTime":
--      REVOKE UPDATE (retired in Phase 6 #130).
--
-- Intentionally retained: *_history INSERT (invoker audit trigger),
-- description_convention (item-master 20261225091507), sample_movement and
-- sample_inventory_balance (invoker post_sample_movement and triggers),
-- plm.* data-sync copy/reconcile tables (20261225090301, 20261225091301), and
-- dflow_prod."merchGroup" UPDATE on backend (tracked in designflow-backend#1450).
--
-- Recoverable: re-GRANT the exact revoked privilege(s) in a forward migration.

BEGIN;
SET LOCAL lock_timeout = '5s';
SET LOCAL statement_timeout = '30s';

DO $g$
BEGIN
  IF current_user <> 'postgres' THEN
    RAISE EXCEPTION '#8661: require postgres';
  END IF;

  IF to_regnamespace('dflow_prod') IS NULL THEN
    RAISE NOTICE '#8661: schema dflow_prod absent; skipping production-only write-grant revocations';
    RETURN;
  END IF;

  IF to_regrole('designflow_prod_backend_grants') IS NULL
     OR to_regrole('designflow_prod_backend_runtime') IS NULL
     OR to_regrole('designflow_prod_item_master_grants') IS NULL
     OR to_regrole('designflow_prod_item_master_runtime') IS NULL
     OR to_regrole('designflow_prod_tracking_grants') IS NULL
     OR to_regrole('designflow_prod_tracking_runtime') IS NULL
     OR to_regrole('designflow_prod_data_sync_runtime') IS NULL THEN
    RAISE EXCEPTION '#8661: expected DesignFlow production roles missing';
  END IF;

  -- 1. backend: RFQStep (read-only)
  REVOKE UPDATE ON TABLE dflow_prod."RFQStep" FROM designflow_prod_backend_grants;

  -- 2. backend: item_customer_selling (owned by item-master)
  REVOKE INSERT, UPDATE, DELETE ON TABLE dflow_prod.item_customer_selling FROM designflow_prod_backend_grants;

  -- 3. backend: coldlion.merch_group_event_log (owned by data-syncing)
  IF to_regclass('coldlion.merch_group_event_log') IS NOT NULL THEN
    REVOKE INSERT ON TABLE coldlion.merch_group_event_log FROM designflow_prod_backend_runtime;
    REVOKE UPDATE (processed_at, reason, rows_touched, status)
      ON TABLE coldlion.merch_group_event_log FROM designflow_prod_backend_runtime;
  END IF;

  -- 4. item-master: groups (read-only)
  REVOKE UPDATE ON TABLE dflow_prod."groups" FROM designflow_prod_item_master_grants;

  -- 5 & 6. tracking: DesignTeamTime and LicensingTime (retired Phase 6 #130)
  REVOKE UPDATE ON TABLE dflow_prod."DesignTeamTime" FROM designflow_prod_tracking_grants;
  REVOKE UPDATE ON TABLE dflow_prod."LicensingTime" FROM designflow_prod_tracking_grants;

  -- Post-conditions: revoked writes refused for each runtime login.
  IF has_table_privilege('designflow_prod_backend_runtime', 'dflow_prod."RFQStep"', 'UPDATE')
     OR has_table_privilege('designflow_prod_backend_runtime', 'dflow_prod.item_customer_selling', 'INSERT')
     OR has_table_privilege('designflow_prod_backend_runtime', 'dflow_prod.item_customer_selling', 'UPDATE')
     OR has_table_privilege('designflow_prod_backend_runtime', 'dflow_prod.item_customer_selling', 'DELETE')
     OR has_table_privilege('designflow_prod_item_master_runtime', 'dflow_prod."groups"', 'UPDATE')
     OR has_table_privilege('designflow_prod_tracking_runtime', 'dflow_prod."DesignTeamTime"', 'UPDATE')
     OR has_table_privilege('designflow_prod_tracking_runtime', 'dflow_prod."LicensingTime"', 'UPDATE') THEN
    RAISE EXCEPTION '#8661: one or more revoked write privileges remain on a runtime login';
  END IF;

  IF to_regclass('coldlion.merch_group_event_log') IS NOT NULL THEN
    IF has_table_privilege('designflow_prod_backend_runtime', 'coldlion.merch_group_event_log', 'INSERT')
       OR has_column_privilege('designflow_prod_backend_runtime', 'coldlion.merch_group_event_log', 'status', 'UPDATE')
       OR has_column_privilege('designflow_prod_backend_runtime', 'coldlion.merch_group_event_log', 'processed_at', 'UPDATE')
       OR has_column_privilege('designflow_prod_backend_runtime', 'coldlion.merch_group_event_log', 'reason', 'UPDATE')
       OR has_column_privilege('designflow_prod_backend_runtime', 'coldlion.merch_group_event_log', 'rows_touched', 'UPDATE') THEN
      RAISE EXCEPTION '#8661: backend runtime still holds write privilege on coldlion.merch_group_event_log';
    END IF;

    IF NOT has_table_privilege('designflow_prod_backend_runtime', 'coldlion.merch_group_event_log', 'SELECT')
       OR NOT has_table_privilege('designflow_prod_data_sync_runtime', 'coldlion.merch_group_event_log', 'INSERT')
       OR NOT has_column_privilege('designflow_prod_data_sync_runtime', 'coldlion.merch_group_event_log', 'status', 'UPDATE') THEN
      RAISE EXCEPTION '#8661: preserved SELECT or data-sync write privilege missing on coldlion.merch_group_event_log';
    END IF;
  END IF;

  -- Post-conditions: SELECT and owning-service writes preserved.
  IF NOT has_table_privilege('designflow_prod_backend_runtime', 'dflow_prod."RFQStep"', 'SELECT')
     OR NOT has_table_privilege('designflow_prod_backend_runtime', 'dflow_prod.item_customer_selling', 'SELECT')
     OR NOT has_table_privilege('designflow_prod_item_master_runtime', 'dflow_prod.item_customer_selling', 'INSERT')
     OR NOT has_table_privilege('designflow_prod_item_master_runtime', 'dflow_prod.item_customer_selling', 'UPDATE')
     OR NOT has_table_privilege('designflow_prod_item_master_runtime', 'dflow_prod.item_customer_selling', 'DELETE')
     OR NOT has_table_privilege('designflow_prod_item_master_runtime', 'dflow_prod."groups"', 'SELECT')
     OR NOT has_table_privilege('designflow_prod_tracking_runtime', 'dflow_prod."DesignTeamTime"', 'SELECT')
     OR NOT has_table_privilege('designflow_prod_tracking_runtime', 'dflow_prod."LicensingTime"', 'SELECT')
     OR NOT has_table_privilege('designflow_prod_tracking_runtime', 'dflow_prod.sample_movement', 'INSERT')
     OR NOT has_table_privilege('designflow_prod_tracking_runtime', 'dflow_prod.sample_inventory_balance', 'UPDATE') THEN
    RAISE EXCEPTION '#8661: one or more preserved SELECT or owning-service write privileges missing';
  END IF;
END
$g$;

COMMIT;
