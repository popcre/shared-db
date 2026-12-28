-- Rollback-only contracts for #8158 step 4: an item counts as seen at its own date or, while it
-- is not marked absent, at the newest complete load. All rows below are synthetic.
-- The migration is applied again here for the reason given in
-- coldlion_slot_presence_view_contracts.sql.
\set ON_ERROR_STOP on
begin;

-- Another company, before the migration: OLD missed the last two loads, CURRENT was in the newest.
insert into coldlion.sync_run (id, endpoint, company_code, status, requested_by, started_at, finished_at, rows_fetched, request_params)
select ('81580000-0000-0000-0000-0000000001' || n || k)::uuid, e, 'ZZCO8158', 'succeeded', 'coldlion-landing sync-masters', t, t, 2, '{"fullSnapshot":true}'
  from (values (1, now() - interval '49 hours'), (2, now() - interval '25 hours'), (3, now() - interval '1 hour')) l(n, t)
  cross join (values (1, '/items'), (2, '/itemDetails')) x(k, e);
insert into coldlion.item_header (company_code, division_code, item_no, run_id, source_hash, fetched_at, first_seen_at, last_seen_at)
values ('ZZCO8158', 'ZZ8158', 'OLD', '81580000-0000-0000-0000-000000000111', repeat('a', 64), now(), now() - interval '49 hours', now() - interval '49 hours'),
       ('ZZCO8158', 'ZZ8158', 'CURRENT', '81580000-0000-0000-0000-000000000131', repeat('a', 64), now(), now() - interval '49 hours', now() - interval '1 hour');
insert into coldlion.item_detail (company_code, division_code, item_no, item_pkey, run_id, source_hash, fetched_at, first_seen_at, last_seen_at)
select company_code, division_code, item_no, 'SKU1', run_id, source_hash, fetched_at, first_seen_at, last_seen_at
  from coldlion.item_header where company_code = 'ZZCO8158';

\ir ../migrations/20261228184752_coldlion_item_presence_marker.sql

-- The migration dates OLD from the first load without it and leaves CURRENT alone.
do $test$
begin
  assert (select array_agg(absent_since order by item_no) from coldlion.item_header where company_code = 'ZZCO8158')
         is not distinct from array[null, now() - interval '25 hours'], 'item_header was dated wrongly';
  assert (select array_agg(absent_since order by item_no) from coldlion.item_detail where company_code = 'ZZCO8158')
         is not distinct from array[null, now() - interval '25 hours'], 'item_detail was dated wrongly';
end
$test$;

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

  -- Applications read the views, never the helper: a signed-in user can read all four.
  set local role authenticated;
  perform last_seen_at from plm.coldlion_item_header limit 1;
  perform last_seen_at from plm.coldlion_item_detail limit 1;
  perform last_seen_at from plm.coldlion_item_merch_group limit 1;
  perform last_seen_at from plm.coldlion_prepack_detail limit 1;
  assert (select last_seen_at from plm.coldlion_item_header where division_code = 'ZZ8158' and item_no = 'UNCHANGED') = c_load, 'signed-in user: present date';
  reset role;
  assert not has_table_privilege('authenticated', 'coldlion.complete_load', 'select')
     and not has_table_privilege('anon', 'coldlion.complete_load', 'select'), 'complete_load is exposed';
end
$test$;

rollback;
