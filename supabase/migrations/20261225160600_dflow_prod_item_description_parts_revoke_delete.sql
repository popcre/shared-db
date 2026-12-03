-- derived-from: none
-- #7045: The item service saves revisions by clearing is_current and inserting
-- a new row. Revoke its unused DELETE grant on the history table. The existing
-- direct-delete trigger still protects history and allows the parent cascade.

revoke delete on table dflow_prod.item_description_parts
  from designflow_prod_item_master_grants;
