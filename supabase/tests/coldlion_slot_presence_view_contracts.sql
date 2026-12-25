-- Rollback-only contract for #8158: plm.coldlion_item_merch_group gives a slot the last-seen
-- date of its item row (item-level slot) or SKU row (SKU-level slot), not the slot's own.
-- The migration is applied again here because this lane replays the sandbox-only file
-- 20261201200000 after it, which puts the old view back; production never runs that file.
-- A later migration that replaces the view must point this line at itself.
-- All rows below are synthetic.
begin;

\ir ../migrations/20261226165404_coldlion_slot_presence_from_item.sql

do $contract$
declare
  p text := 'Z' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 6));
  v_run uuid;
  v_item timestamptz := now() - interval '1 hour';
  v_sku timestamptz := now() - interval '2 hours';
  v_old timestamptz := now() - interval '10 days';
begin
  insert into coldlion.sync_run (endpoint, company_code, status, requested_by, started_at, finished_at)
  values ('/items', 'EDGEHOME', 'succeeded', '8158-contract', now(), now()) returning id into v_run;
  insert into coldlion.item_header (company_code, division_code, item_no, run_id, fetched_at, source_hash, first_seen_at, last_seen_at)
  values ('EDGEHOME', 'CW001', p, v_run, now(), repeat('d', 64), v_old, v_item);
  insert into coldlion.item_detail (company_code, division_code, item_no, item_pkey, run_id, fetched_at, source_hash, first_seen_at, last_seen_at)
  values ('EDGEHOME', 'CW001', p, 'SKU1', v_run, now(), repeat('d', 64), v_old, v_sku);
  insert into coldlion.item_merch_group (company_code, division_code, item_no, item_pkey, slot_no, mg_code, run_id, fetched_at, source_hash, first_seen_at, last_seen_at)
  values ('EDGEHOME', 'CW001', p, null, 1, 'AA', v_run, now(), repeat('e', 64), v_old, v_old),
         ('EDGEHOME', 'CW001', p, 'SKU1', 1, 'AA', v_run, now(), repeat('e', 64), v_old, v_old);
  if (select count(*) from plm.coldlion_item_merch_group where item_no = p) is distinct from 2 then
    raise exception 'the view does not give one row per slot';
  end if;
  if (select last_seen_at from plm.coldlion_item_merch_group where item_no = p and item_pkey is null) is distinct from v_item
     or (select last_seen_at from plm.coldlion_item_merch_group where item_no = p and item_pkey = 'SKU1') is distinct from v_sku then
    raise exception 'the view did not give the item or SKU row''s last-seen date';
  end if;
end
$contract$;

rollback;
