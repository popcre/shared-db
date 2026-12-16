-- REVERSE (switch-back) copy for shared-db#4251, claim #7752. Merged ONLY to switch back; the
-- version (20261225193137) is re-reserved at that time if newer migrations have landed. Data parity is checked
-- read-only after apply (#1285).
-- Freezes writes on the 12 plm tables (same
-- four grant roles), then replace the 12 dflow_prod tables with the
-- plm rows written while production pointed at plm, then advance dflow_prod identity
-- sequences past every id plm issued. Same guards as the forward copy. Needs Uma's approval
-- as part of the approved rollback; only plm is read.
do $columns$
declare v_bad text;
begin
  with c as (
    select table_schema s, table_name t, column_name n, data_type d
    from information_schema.columns
    where table_schema in ('plm', 'dflow_prod')
      and table_name in ('GridAccessLevel', 'GridChildrenLayout', 'GridChildrenLayoutOrder', 'GridLayout', 'GridViewState', 'grid_cell_notes', 'UDFComponent', 'UDFElement', 'UDFElementType', 'UDFGroup', 'UDFQuery', 'UDFTable')
  )
  select string_agg(format('%s.%s.%s', s, t, n), ', ') into v_bad
  from (
    (select 'plm' s, t, n, d from c where s = 'plm'
     except select 'plm', t, n, d from c where s = 'dflow_prod')
    union all
    (select 'dflow_prod', t, n, d from c where s = 'dflow_prod'
     except select 'dflow_prod', t, n, d from c where s = 'plm')
  ) x;
  if v_bad is not null then
    raise exception '#4251: column sets differ between plm and dflow_prod: %', v_bad;
  end if;
  if (select count(distinct table_name) from information_schema.columns
      where table_schema = 'dflow_prod' and table_name in ('GridAccessLevel', 'GridChildrenLayout', 'GridChildrenLayoutOrder', 'GridLayout', 'GridViewState', 'grid_cell_notes', 'UDFComponent', 'UDFElement', 'UDFElementType', 'UDFGroup', 'UDFQuery', 'UDFTable')) <> 12 then
    raise exception '#4251: a plm table of the move group is missing';
  end if;
end
$columns$;

lock table plm."GridAccessLevel", plm."GridChildrenLayout", plm."GridChildrenLayoutOrder", plm."GridLayout", plm."GridViewState", plm.grid_cell_notes, plm."UDFComponent", plm."UDFElement", plm."UDFElementType", plm."UDFGroup", plm."UDFQuery", plm."UDFTable" in share mode;
lock table dflow_prod."GridAccessLevel", dflow_prod."GridChildrenLayout", dflow_prod."GridChildrenLayoutOrder", dflow_prod."GridLayout", dflow_prod."GridViewState", dflow_prod.grid_cell_notes, dflow_prod."UDFComponent", dflow_prod."UDFElement", dflow_prod."UDFElementType", dflow_prod."UDFGroup", dflow_prod."UDFQuery", dflow_prod."UDFTable" in access exclusive mode;

revoke insert, update, delete on table plm."GridAccessLevel", plm."GridChildrenLayout", plm."GridChildrenLayoutOrder", plm."GridLayout", plm."GridViewState", plm.grid_cell_notes, plm."UDFComponent", plm."UDFElement", plm."UDFElementType", plm."UDFGroup", plm."UDFQuery", plm."UDFTable"
  from designflow_prod_backend_grants, designflow_prod_item_master_grants,
  designflow_prod_tracking_grants, designflow_prod_data_sync_grants;


delete from dflow_prod."GridAccessLevel";
insert into dflow_prod."GridAccessLevel" (id, col_id, col_access_level, access, grid_id) overriding system value
  select id, col_id, col_access_level, access, grid_id from plm."GridAccessLevel";

delete from dflow_prod."GridChildrenLayout";
insert into dflow_prod."GridChildrenLayout" (id, field, filter, hide, "cellRenderer", "checkboxSelection", "rowDrag", "rowGroup", width, col_pinned, col_order, user_id_fk, layout_name, "GridLayout_id_fk", grid_id, std_prod_id_fk, "columnGroupShow", "headerName", factory_id_fk) overriding system value
  select id, field, filter, hide, "cellRenderer", "checkboxSelection", "rowDrag", "rowGroup", width, col_pinned, col_order, user_id_fk, layout_name, "GridLayout_id_fk", grid_id, std_prod_id_fk, "columnGroupShow", "headerName", factory_id_fk from plm."GridChildrenLayout";

delete from dflow_prod."GridChildrenLayoutOrder";
insert into dflow_prod."GridChildrenLayoutOrder" (id, field, layout_name, user_id_fk, col_order, hide, "cellRenderer", "checkboxSelection", "rowDrag", "rowGroup", width, col_pinned, "GridLayout_id_fk", grid_id, std_prod_id_fk, "columnGroupShow", "headerName", factory_id_fk, filter) overriding system value
  select id, field, layout_name, user_id_fk, col_order, hide, "cellRenderer", "checkboxSelection", "rowDrag", "rowGroup", width, col_pinned, "GridLayout_id_fk", grid_id, std_prod_id_fk, "columnGroupShow", "headerName", factory_id_fk, filter from plm."GridChildrenLayoutOrder";

delete from dflow_prod."GridLayout";
insert into dflow_prod."GridLayout" (id, field, filter, hide, "cellRenderer", "checkboxSelection", "rowDrag", "rowGroup", width, "companyCode_name", "divisionCode_name", col_pinned, col_order, user_id_fk, layout_name, col_id, grid_id, "headerName", std_prod_id_fk, editable, "cellEditor") overriding system value
  select id, field, filter, hide, "cellRenderer", "checkboxSelection", "rowDrag", "rowGroup", width, "companyCode_name", "divisionCode_name", col_pinned, col_order, user_id_fk, layout_name, col_id, grid_id, "headerName", std_prod_id_fk, editable, "cellEditor" from plm."GridLayout";

delete from dflow_prod."GridViewState";
insert into dflow_prod."GridViewState" (id, user_id_fk, grid_id, view_name, column_state, filter_model, created_at, updated_at, is_default, column_group_state) overriding system value
  select id, user_id_fk, grid_id, view_name, column_state, filter_model, created_at, updated_at, is_default, column_group_state from plm."GridViewState";

delete from dflow_prod.grid_cell_notes;
insert into dflow_prod.grid_cell_notes (id, grid_type, row_id, col_id, note_text, note_author, note_read_only, created_at, updated_at, note_author_user_id)
  select id, grid_type, row_id, col_id, note_text, note_author, note_read_only, created_at, updated_at, note_author_user_id from plm.grid_cell_notes;

delete from dflow_prod."UDFComponent";
insert into dflow_prod."UDFComponent" ("UDFComponent_id", "UDFComponent_name") overriding system value
  select "UDFComponent_id", "UDFComponent_name" from plm."UDFComponent";

delete from dflow_prod."UDFElement";
insert into dflow_prod."UDFElement" ("UDFElement_id", "UDFElement_display_name", "UDFElement_layer", "UDFElement_visibility", "UDFElement_width", "UDFElement_height", "UDFElement_data_key", "UDFGroup_id_fk", "UDFElement_component_id_fk", "UDFElement_type_id_fk", "UDFElement_table_id_fk") overriding system value
  select "UDFElement_id", "UDFElement_display_name", "UDFElement_layer", "UDFElement_visibility", "UDFElement_width", "UDFElement_height", "UDFElement_data_key", "UDFGroup_id_fk", "UDFElement_component_id_fk", "UDFElement_type_id_fk", "UDFElement_table_id_fk" from plm."UDFElement";

delete from dflow_prod."UDFElementType";
insert into dflow_prod."UDFElementType" ("UDFElementType_id", "UDFElementType_name") overriding system value
  select "UDFElementType_id", "UDFElementType_name" from plm."UDFElementType";

delete from dflow_prod."UDFGroup";
insert into dflow_prod."UDFGroup" ("UDFGroup_id", "UDFGroup_name", "UDFGroup_layer") overriding system value
  select "UDFGroup_id", "UDFGroup_name", "UDFGroup_layer" from plm."UDFGroup";

delete from dflow_prod."UDFQuery";
insert into dflow_prod."UDFQuery" ("UDFQuery_id", "UDFQuery_column_name", "UDFQuery_condition")
  select "UDFQuery_id", "UDFQuery_column_name", "UDFQuery_condition" from plm."UDFQuery";

delete from dflow_prod."UDFTable";
insert into dflow_prod."UDFTable" ("UDFTable_id", "UDFTable_name", "UDFTable_primary_id", "UDFElement_id_fk", "UDFTable_associate_type", "UDFComponent_id_fk", "UDFTable_foreignKey", "UDFTable_targetKey", "UDFTable_query_id_fk", container_id, nickname)
  select "UDFTable_id", "UDFTable_name", "UDFTable_primary_id", "UDFElement_id_fk", "UDFTable_associate_type", "UDFComponent_id_fk", "UDFTable_foreignKey", "UDFTable_targetKey", "UDFTable_query_id_fk", container_id, nickname from plm."UDFTable";

select setval(pg_get_serial_sequence('dflow_prod."GridAccessLevel"', 'id'),
  greatest(greatest((select coalesce(max("id"), 0) from dflow_prod."GridAccessLevel"),
           (select coalesce(pg_sequence_last_value(pg_get_serial_sequence('plm."GridAccessLevel"', 'id')::regclass), 0))) + 1,
           (select seqmin from pg_sequence where seqrelid = pg_get_serial_sequence('dflow_prod."GridAccessLevel"', 'id')::regclass)),
  false);
select setval(pg_get_serial_sequence('dflow_prod."GridChildrenLayout"', 'id'),
  greatest(greatest((select coalesce(max("id"), 0) from dflow_prod."GridChildrenLayout"),
           (select coalesce(pg_sequence_last_value(pg_get_serial_sequence('plm."GridChildrenLayout"', 'id')::regclass), 0))) + 1,
           (select seqmin from pg_sequence where seqrelid = pg_get_serial_sequence('dflow_prod."GridChildrenLayout"', 'id')::regclass)),
  false);
select setval(pg_get_serial_sequence('dflow_prod."GridChildrenLayoutOrder"', 'id'),
  greatest(greatest((select coalesce(max("id"), 0) from dflow_prod."GridChildrenLayoutOrder"),
           (select coalesce(pg_sequence_last_value(pg_get_serial_sequence('plm."GridChildrenLayoutOrder"', 'id')::regclass), 0))) + 1,
           (select seqmin from pg_sequence where seqrelid = pg_get_serial_sequence('dflow_prod."GridChildrenLayoutOrder"', 'id')::regclass)),
  false);
select setval(pg_get_serial_sequence('dflow_prod."GridLayout"', 'id'),
  greatest(greatest((select coalesce(max("id"), 0) from dflow_prod."GridLayout"),
           (select coalesce(pg_sequence_last_value(pg_get_serial_sequence('plm."GridLayout"', 'id')::regclass), 0))) + 1,
           (select seqmin from pg_sequence where seqrelid = pg_get_serial_sequence('dflow_prod."GridLayout"', 'id')::regclass)),
  false);
select setval(pg_get_serial_sequence('dflow_prod."GridViewState"', 'id'),
  greatest(greatest((select coalesce(max("id"), 0) from dflow_prod."GridViewState"),
           (select coalesce(pg_sequence_last_value(pg_get_serial_sequence('plm."GridViewState"', 'id')::regclass), 0))) + 1,
           (select seqmin from pg_sequence where seqrelid = pg_get_serial_sequence('dflow_prod."GridViewState"', 'id')::regclass)),
  false);
select setval(pg_get_serial_sequence('dflow_prod."UDFComponent"', 'UDFComponent_id'),
  greatest(greatest((select coalesce(max("UDFComponent_id"), 0) from dflow_prod."UDFComponent"),
           (select coalesce(pg_sequence_last_value(pg_get_serial_sequence('plm."UDFComponent"', 'UDFComponent_id')::regclass), 0))) + 1,
           (select seqmin from pg_sequence where seqrelid = pg_get_serial_sequence('dflow_prod."UDFComponent"', 'UDFComponent_id')::regclass)),
  false);
select setval(pg_get_serial_sequence('dflow_prod."UDFElement"', 'UDFElement_id'),
  greatest(greatest((select coalesce(max("UDFElement_id"), 0) from dflow_prod."UDFElement"),
           (select coalesce(pg_sequence_last_value(pg_get_serial_sequence('plm."UDFElement"', 'UDFElement_id')::regclass), 0))) + 1,
           (select seqmin from pg_sequence where seqrelid = pg_get_serial_sequence('dflow_prod."UDFElement"', 'UDFElement_id')::regclass)),
  false);
select setval(pg_get_serial_sequence('dflow_prod."UDFElementType"', 'UDFElementType_id'),
  greatest(greatest((select coalesce(max("UDFElementType_id"), 0) from dflow_prod."UDFElementType"),
           (select coalesce(pg_sequence_last_value(pg_get_serial_sequence('plm."UDFElementType"', 'UDFElementType_id')::regclass), 0))) + 1,
           (select seqmin from pg_sequence where seqrelid = pg_get_serial_sequence('dflow_prod."UDFElementType"', 'UDFElementType_id')::regclass)),
  false);
select setval(pg_get_serial_sequence('dflow_prod."UDFGroup"', 'UDFGroup_id'),
  greatest(greatest((select coalesce(max("UDFGroup_id"), 0) from dflow_prod."UDFGroup"),
           (select coalesce(pg_sequence_last_value(pg_get_serial_sequence('plm."UDFGroup"', 'UDFGroup_id')::regclass), 0))) + 1,
           (select seqmin from pg_sequence where seqrelid = pg_get_serial_sequence('dflow_prod."UDFGroup"', 'UDFGroup_id')::regclass)),
  false);

grant insert, update on table dflow_prod."GridAccessLevel", dflow_prod."GridChildrenLayoutOrder",
  dflow_prod."GridLayout", dflow_prod."GridViewState" to designflow_prod_backend_grants;
grant insert on table dflow_prod."GridChildrenLayout" to designflow_prod_backend_grants;
grant insert, update, delete on table dflow_prod.grid_cell_notes
  to designflow_prod_backend_grants, designflow_prod_item_master_grants, designflow_prod_tracking_grants;

do $frozen$
begin
  if exists (
    select 1 from pg_roles r
    cross join unnest(array['GridAccessLevel','GridChildrenLayout','GridChildrenLayoutOrder','GridLayout',
      'GridViewState','grid_cell_notes','UDFComponent','UDFElement','UDFElementType','UDFGroup','UDFQuery','UDFTable']) t
    where r.rolname not in ('postgres', 'supabase_admin') and left(r.rolname, 3) <> 'pg_'
      and has_table_privilege(r.oid, format('plm.%I', t), 'INSERT,UPDATE,DELETE'))
  then raise exception '#4251: an application role can still write plm move-group tables'; end if;
end
$frozen$;
