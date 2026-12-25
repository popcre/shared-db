-- Contracts for 20261226170502_popdam_status_tables_in_place_updates.sql (#8159).
-- One transaction, rolled back; no fixture survives.
begin;

do $contracts$
declare
  c_old constant uuid := '00000000-0000-4000-8000-000000008151';
  c_run constant uuid := '00000000-0000-4000-8000-000000008159';
  c_seen constant oid := 'public.style_guide_file_crawl_seen'::regclass;
  c_agents constant oid := 'public.agent_registrations'::regclass;
  v_agent uuid;
  v_before bigint;
  v_plain bigint;
  v_indexed bigint;
  v_bad text;
begin
  -- 1. no index holds a column that changes on every status write
  select string_agg(i.indexrelid::regclass::text, ', ') into v_bad
    from pg_index i
    join pg_attribute a on a.attrelid = i.indrelid and a.attnum = any (i.indkey::int2[])
   where (i.indrelid = c_seen and a.attname in ('crawl_run_id', 'last_seen_at'))
      or (i.indrelid = c_agents and a.attname in ('last_heartbeat', 'metadata'));
  if v_bad is not null then
    raise exception 'FAILED: status columns are not indexed: %', v_bad;
  end if;
  raise notice 'PASSED: status columns are not indexed';

  -- 2. a crawl stamps its rows in place
  insert into public.style_guide_crawl_runs (id, status, files_found)
  values (c_old, 'pending', 500), (c_run, 'pending', 450);
  insert into public.style_guide_files
    (crawl_run_id, root_label, relative_path, directory_path, filename, basename_no_ext,
     file_extension, normalized_name, property_folder, style_guide_folder, size_bytes, modified_at, is_active)
  select c_old, 'R8159', format('L/f%s.pdf', n), 'L', format('f%s.pdf', n), format('f%s', n),
         'pdf', format('f%s', n), 'P', 'G', 1, timestamptz '2026-01-01 00:00:00+00', true
    from generate_series(1, 500) n;

  v_before := pg_stat_get_xact_tuples_hot_updated(c_seen);
  update public.style_guide_file_crawl_seen s
     set crawl_run_id = c_run, last_seen_at = now()
    from public.style_guide_files f
   where f.id = s.style_guide_file_id and s.root_label = 'R8159'
     and substring(f.filename from '[0-9]+')::int % 10 = 0;
  if pg_stat_get_xact_tuples_hot_updated(c_seen) - v_before <= 40 then
    raise exception 'FAILED: over 80%% of crawl updates are in place: % of 50',
      pg_stat_get_xact_tuples_hot_updated(c_seen) - v_before;
  end if;
  raise notice 'PASSED: over 80%% of crawl updates are in place';

  -- 3. the count does not depend on the index
  v_plain := public.count_style_guide_crawl_seen('R8159', c_run);
  create index idx_sg_file_crawl_seen_8159_probe
    on public.style_guide_file_crawl_seen (root_label, crawl_run_id, style_guide_file_id);
  set local enable_seqscan = off;
  v_indexed := public.count_style_guide_crawl_seen('R8159', c_run);
  set local enable_seqscan = on;
  if v_plain is distinct from 50 or v_indexed is distinct from v_plain then
    raise exception 'FAILED: crawl count returns the same number without the index: % and %', v_plain, v_indexed;
  end if;
  raise notice 'PASSED: crawl count returns the same number without the index';

  -- 4. an agent heartbeat is saved, in place
  insert into public.agent_registrations (agent_name, agent_type, agent_key_hash, last_heartbeat)
  values ('contract-8159', 'bridge', 'contract-8159', now() - interval '1 hour')
  returning id into v_agent;
  v_before := pg_stat_get_xact_tuples_hot_updated(c_agents);
  perform public.agent_registrations_apply_metadata(v_agent, '{"a":1}'::jsonb, '{}'::text[], now());
  if (select last_heartbeat from public.agent_registrations where id = v_agent) is distinct from now()
     or pg_stat_get_xact_tuples_hot_updated(c_agents) - v_before <> 1 then
    raise exception 'FAILED: an agent heartbeat is saved in place';
  end if;
  raise notice 'PASSED: an agent heartbeat is saved in place';
end
$contracts$;

rollback;
