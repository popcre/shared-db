-- Rollback-only contracts for #8158 step 4: an item counts as seen at its own date or, while it
-- is not marked absent, at the newest complete load. All rows below are synthetic.
-- The migration is applied again here for the reason given in
-- coldlion_slot_presence_view_contracts.sql.
\set ON_ERROR_STOP on
begin;

\ir ../migrations/20261228184752_coldlion_item_presence_marker.sql

insert into ingest.sync_run (id, source_system, source_name, status, started_at, metadata) values
  ('81580000-0000-0000-0000-000000000001', 'coldlion', 'item_taxonomy_resolver', 'succeeded', now() - interval '6 hours', '{"absence_judged":true}'),
  ('81580000-0000-0000-0000-000000000002', 'coldlion', 'item_taxonomy_resolver', 'succeeded', now(), '{}');
delete from plm.item_import;
delete from coldlion.item_header;

insert into coldlion.sync_run (id, endpoint, company_code, status, requested_by, started_at, finished_at, rows_fetched, request_params) values
  ('81580000-0000-0000-0000-00000000000a', '/items', 'EDGEHOME', 'succeeded', 'coldlion-landing sync-masters', now() - interval '1 hour', now() - interval '1 hour', 11, '{"fullSnapshot":true}'),
  ('81580000-0000-0000-0000-00000000000b', '/itemDetails', 'EDGEHOME', 'succeeded', 'coldlion-landing sync-masters', now() - interval '1 hour', now() - interval '1 hour', 11, '{"fullSnapshot":true}');

insert into plm.item_import (company_code, division_code, item_no, merch_groups, raw)
select 'EDGEHOME', 'ZZ8158', 'LISTED' || g, '{}', '{}' from generate_series(1, 10) g;
-- Nothing has rewritten these rows for 49 hours. Only GONE is marked absent.
insert into coldlion.item_header (company_code, division_code, item_no, run_id, source_hash, fetched_at, first_seen_at, last_seen_at, absent_since)
select 'EDGEHOME', 'ZZ8158', n, '81580000-0000-0000-0000-00000000000a', repeat('a', 64), now() - interval '49 hours',
       now() - interval '90 days', now() - interval '49 hours', case when n = 'GONE' then now() - interval '25 hours' end
  from (select 'LISTED' || g n from generate_series(1, 10) g union all values ('UNCHANGED'), ('GONE')) x;
insert into coldlion.item_detail (company_code, division_code, item_no, item_pkey, run_id, source_hash, fetched_at, first_seen_at, last_seen_at, absent_since)
select h.company_code, h.division_code, h.item_no, 'SKU1', '81580000-0000-0000-0000-00000000000b', h.source_hash, h.fetched_at, h.first_seen_at, h.last_seen_at, h.absent_since
  from coldlion.item_header h where h.item_no in ('UNCHANGED', 'GONE');
insert into plm.item (item_number, status, source_system, source_id, coldlion_missing_since)
select 'ZZ8158' || n, 'active', 'coldlion', 'EDGEHOME|ZZ8158|' || n, now() - interval '6 hours' from (values ('UNCHANGED'), ('GONE')) v(n);

do $test$
declare
  c_run constant uuid := '81580000-0000-0000-0000-000000000002';
  c_load constant timestamptz := now() - interval '1 hour';
  c_old constant timestamptz := now() - interval '49 hours';
  v jsonb;
  v_case record;
begin
  -- The views show the newest complete load for a present row and the old date for an absent one.
  assert (select last_seen_at from plm.coldlion_item_header where division_code = 'ZZ8158' and item_no = 'UNCHANGED') = c_load, 'header view: present date';
  assert (select last_seen_at from plm.coldlion_item_header where division_code = 'ZZ8158' and item_no = 'GONE') = c_old, 'header view: absent date';
  assert (select last_seen_at from plm.coldlion_item_detail where division_code = 'ZZ8158' and item_no = 'UNCHANGED') = c_load, 'detail view: present date';
  assert (select last_seen_at from plm.coldlion_item_detail where division_code = 'ZZ8158' and item_no = 'GONE') = c_old, 'detail view: absent date';

  -- incomplete run never retires items: none of these is a complete, recent load, so the rows
  -- are 49 hours old, nothing is judged and nothing is retired.
  for v_case in select * from (values
      ('failed run', 'status = ''failed'', error_message = ''contract'''),
      ('empty run', 'rows_fetched = 0'),
      ('partial run', 'request_params = ''{}'''),
      ('item sweep', 'requested_by = ''coldlion-item-sweep'''),
      ('stopped loader', 'started_at = now() - interval ''60 hours'', finished_at = now() - interval ''60 hours''')) c(name, change)
  loop
    begin
      execute format('update coldlion.sync_run set %s where id = %L', v_case.change, '81580000-0000-0000-0000-00000000000a');
      v := plm.retire_coldlion_absent_items(c_run, 10, true, true);
      assert not (v ->> 'judged')::boolean, format('%s was judged: %s', v_case.name, v);
      assert (select count(*) from plm.item where item_number like 'ZZ8158%' and status = 'active') = 2, format('%s retired an item', v_case.name);
      raise exception 'UNDO';
    exception when raise_exception then
      if sqlerrm <> 'UNDO' then raise; end if;
    end;
  end loop;

  -- unchanged item is not retired after 48 hours; absent item is still retired.
  v := plm.retire_coldlion_absent_items(c_run, 10, true, true);
  assert (v ->> 'judged')::boolean and (v ->> 'retired')::int = 1, format('expected exactly GONE: %s', v);
  assert (select status from plm.item where item_number = 'ZZ8158UNCHANGED') = 'active', 'an unchanged item was retired';
  assert (select status from plm.item where item_number = 'ZZ8158GONE') = 'inactive', 'an absent item stayed active';

  -- A returning item counts as seen again.
  update coldlion.item_header set absent_since = null where division_code = 'ZZ8158' and item_no = 'GONE';
  update plm.item set status = 'active' where item_number = 'ZZ8158GONE';
  v := plm.retire_coldlion_absent_items(c_run, 10, true, true);
  assert (v ->> 'candidates')::int = 0, format('a returned item was retired: %s', v);

  -- Applications read the views, never the helper.
  assert not has_table_privilege('authenticated', 'coldlion.complete_load', 'select')
     and not has_table_privilege('anon', 'coldlion.complete_load', 'select'), 'complete_load is exposed';
end
$test$;

rollback;
