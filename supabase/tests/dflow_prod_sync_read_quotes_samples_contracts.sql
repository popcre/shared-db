-- The Data Syncing runtime may read exactly the six quote and sample columns its
-- report counts, no other column of those relations, and may write to none.
do $test$
declare
  g constant text := 'designflow_prod_data_sync_grants';
  bad text;
begin
  if to_regclass('dflow_prod."RFQItem"') is null or to_regclass('dflow_prod.sample') is null
     or to_regclass('dflow_prod.sample_global_status') is null or to_regrole(g) is null then
    return;
  end if;
  with wanted(rel, col) as (values
    ('RFQItem', 'rfqItem_source_item_id'), ('RFQItem', 'rfqItem_archive'),
    ('sample', 'sample_id_pk'), ('sample', 'item_id_fk'),
    ('sample_global_status', 'sample_id_pk'), ('sample_global_status', 'derived_status')
  ), actual as (
    select c.relname::text as rel, a.attname::text as col,
           has_column_privilege(g, c.oid, a.attnum, 'SELECT') as readable,
           has_column_privilege(g, c.oid, a.attnum, 'INSERT') or has_column_privilege(g, c.oid, a.attnum, 'UPDATE') as writable
    from pg_class c
    join pg_attribute a on a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped
    where c.relnamespace = 'dflow_prod'::regnamespace
      and c.relname in ('RFQItem', 'sample', 'sample_global_status')
  )
  select string_agg(coalesce(a.rel, w.rel) || '.' || coalesce(a.col, w.col), ', ') into bad
  from actual a full join wanted w on w.rel = a.rel and w.col = a.col
  where coalesce(a.readable, false) <> (w.col is not null) or coalesce(a.writable, false);
  if bad is not null then
    raise exception 'data sync access to quotes or samples is not exactly the six read-only columns: %', bad;
  end if;
  if has_table_privilege(g, 'dflow_prod."RFQItem"', 'DELETE') or has_table_privilege(g, 'dflow_prod."RFQItem"', 'TRUNCATE')
     or has_table_privilege(g, 'dflow_prod.sample', 'DELETE') or has_table_privilege(g, 'dflow_prod.sample', 'TRUNCATE') then
    raise exception 'data sync can remove quotes or samples';
  end if;
end
$test$;
