-- popdam3#2206: public.popsg_file_official_properties(uuid[]) contracts.
-- Synthetic rows only; rolled back at end.
begin;

do $t$
declare
  v_fn regprocedure := to_regprocedure('public.popsg_file_official_properties(uuid[])');
  c_mickey constant text := 'dcpvault:properties/mi/mickey-mouse-standard-character';
  v_crawl uuid := '22060000-0000-4000-8000-000000000001';
  v_meta uuid := '22060000-0000-4000-8000-000000000002';
  v_sg uuid := '22060000-0000-4000-8000-000000000003';
  v_a uuid[] := array[
    '22060000-0000-4000-8000-000000000011', '22060000-0000-4000-8000-000000000012',
    '22060000-0000-4000-8000-000000000013', '22060000-0000-4000-8000-000000000014',
    '22060000-0000-4000-8000-000000000015', '22060000-0000-4000-8000-000000000016',
    '22060000-0000-4000-8000-000000000017', '22060000-0000-4000-8000-000000000018',
    '22060000-0000-4000-8000-000000000019', '22060000-0000-4000-8000-00000000001a'];
  v_f uuid[] := array[
    '22060000-0000-4000-8000-000000000021', '22060000-0000-4000-8000-000000000022',
    '22060000-0000-4000-8000-000000000023', '22060000-0000-4000-8000-000000000024',
    '22060000-0000-4000-8000-000000000025', '22060000-0000-4000-8000-000000000026',
    '22060000-0000-4000-8000-000000000027', '22060000-0000-4000-8000-000000000028',
    '22060000-0000-4000-8000-000000000029', '22060000-0000-4000-8000-00000000002a'];
  v_res uuid[] := array[
    '22060000-0000-4000-8000-000000000031', '22060000-0000-4000-8000-000000000032',
    '22060000-0000-4000-8000-000000000033', '22060000-0000-4000-8000-000000000034',
    '22060000-0000-4000-8000-000000000035', '22060000-0000-4000-8000-000000000036',
    '22060000-0000-4000-8000-000000000037', '22060000-0000-4000-8000-000000000038',
    '22060000-0000-4000-8000-000000000039', '22060000-0000-4000-8000-00000000003a'];
  v_mapping uuid;
  v_got text;
begin
  if v_fn is null
     or not has_function_privilege('service_role', v_fn, 'execute')
     or has_function_privilege('authenticated', v_fn, 'execute')
     or has_function_privilege('anon', v_fn, 'execute')
     or has_function_privilege('public', v_fn, 'execute') then
    raise exception 'Expected worker-only execute privileges on popsg_file_official_properties(uuid[])';
  end if;
  if (select count(*) from public.popsg_file_official_properties(null)) <> 0
     or (select count(*) from public.popsg_file_official_properties('{}'::uuid[])) <> 0 then
    raise exception 'Expected 0 rows for null/empty p_file_ids';
  end if;

  -- Creative side: ten assets under eight names ("two" and "six" are used by two different assets).
  insert into plm.dcp_crawl (
    crawl_id, captured_on, portal_base_url, crawler_version, account_scope, line_of_business,
    started_at, captured_by, private_source_commit, source_system, status, run_kind
  ) values (
    v_crawl, '2026-12-25', 'https://example.invalid', 'test-1', 'zz2206', 'test',
    now(), 'contract-test', repeat('0', 40), 'disney_dcpvault', 'running', 'full'
  );
  insert into plm.dcp_style_guide (id, source_system, source_path, folder_name, region, year_segment)
  values (v_sg, 'disney_dcpvault', '/zz2206/guide', 'ZZ2206 Guide', 'NA', '2026');
  insert into plm.dcp_asset (id, source_system, source_path, style_guide_id, file_name)
  values
    (v_a[1], 'disney_dcpvault', '/zz2206/a/ZZ2206_One.PSD', v_sg, 'ZZ2206_One.PSD'),
    (v_a[2], 'disney_dcpvault', '/zz2206/a/ZZ2206_Two.ai', v_sg, 'ZZ2206_Two.ai'),
    (v_a[3], 'disney_dcpvault', '/zz2206/b/ZZ2206_Two.ai', v_sg, 'ZZ2206_Two.ai'),
    (v_a[4], 'disney_dcpvault', '/zz2206/a/ZZ2206_Three.ai', v_sg, 'ZZ2206_Three.ai'),
    (v_a[5], 'disney_dcpvault', '/zz2206/a/ZZ2206_Four.ai', v_sg, 'ZZ2206_Four.ai'),
    (v_a[6], 'disney_dcpvault', '/zz2206/a/ZZ2206_Five.ai', v_sg, 'ZZ2206_Five.ai'),
    (v_a[7], 'disney_dcpvault', '/zz2206/a/ZZ2206_Six.ai', v_sg, 'ZZ2206_Six.ai'),
    (v_a[8], 'disney_dcpvault', '/zz2206/b/ZZ2206_Six.ai', v_sg, 'ZZ2206_Six.ai'),
    (v_a[9], 'disney_dcpvault', '/zz2206/a/ZZ2206_Seven.ai', v_sg, 'ZZ2206_Seven.ai'),
    (v_a[10], 'disney_dcpvault', '/zz2206/a/ZZ2206_Eight.ai', v_sg, 'ZZ2206_Eight.ai');
  insert into plm.dcp_asset_crawl (crawl_id, dcp_asset_id, observed_row_hash)
  select v_crawl, a, repeat('0', 64) from unnest(v_a) a;
  insert into plm.dcp_metadata_run (
    metadata_run_id, source_crawl_id, captured_on, endpoint_suffix, crawler_version,
    captured_by, private_source_commit, assets_expected, status, started_at
  ) values (
    v_meta, v_crawl, '2026-12-25', '/zz2206', 'test-1', 'contract-test', repeat('0', 40), 10, 'running', now()
  );
  insert into plm.dcp_metadata_asset (
    metadata_run_id, source_crawl_id, dcp_asset_id, fetch_status, retrieved_at, source_hash, raw_metadata
  ) select v_meta, v_crawl, a, 'success', now(), repeat('a', 64), '{}'::jsonb from unnest(v_a) a;

  insert into plm.dcp_property (source_system, source_id)
  select 'disney_dcpvault', s from unnest(array['zz2206:p1', 'zz2206:p2', 'zz2206:old', 'dcpvault:zz2206/pending', 'zz2206:queued', 'dcpvault:zz2206/conflict', c_mickey]) s
  where not exists (select 1 from plm.dcp_property p where p.source_id = s);
  insert into plm.dcp_asset_property_observation (metadata_run_id, dcp_asset_id, dcp_property_id, fetch_status)
  select v_meta, x.asset, p.id, 'success'
  from (values
    (v_a[1], 'zz2206:p1'), (v_a[2], 'zz2206:p1'), (v_a[3], 'zz2206:p2'),
    (v_a[4], 'zz2206:p1'), (v_a[4], c_mickey), (v_a[5], 'zz2206:old'), (v_a[6], 'dcpvault:zz2206/pending'),
    (v_a[7], 'zz2206:p1'), (v_a[9], 'zz2206:queued'), (v_a[10], 'dcpvault:zz2206/conflict')
  ) x(asset, pid)
  join plm.dcp_property p on p.source_id = x.pid;

  -- Submission names and the decisions that lead to them.
  insert into plm.opa_property (licensed_property_id, property_name) values
    (-2206001, 'ZZ2206 Official One'), (-2206002, 'ZZ2206 Official Two'), (-2206003, 'ZZ2206 All Mickeys');
  insert into plm.dcp_opa_property_resolution (
    resolution_id, source_system, source_table, source_property_id, decision_version, approval_status,
    supersedes_resolution_id, evidence_reference, evidence_sha256, decision_reason, approved_at, approved_by,
    creative_decision_state
  ) values
    (v_res[1], 'disney_dcpvault', 'plm.dcp_property', 'zz2206:p1', 1, 'approved', null, 'synthetic', repeat('1', 64), 'synthetic', now(), 'contract', 'mapped'),
    (v_res[2], 'disney_dcpvault', 'plm.dcp_property', 'zz2206:p2', 1, 'approved', null, 'synthetic', repeat('2', 64), 'synthetic', now(), 'contract', 'mapped'),
    (v_res[3], 'disney_dcpvault', 'plm.dcp_property', 'zz2206:old', 1, 'approved', null, 'synthetic', repeat('3', 64), 'synthetic', now(), 'contract', 'mapped'),
    (v_res[4], 'disney_dcpvault', 'plm.dcp_property', 'zz2206:old', 2, 'approved', v_res[3], 'synthetic', repeat('4', 64), 'synthetic', now(), 'contract', 'excluded'),
    (v_res[5], 'disney_dcpvault', 'plm.dcp_property', 'dcpvault:zz2206/pending', 1, 'pending', null, 'synthetic', repeat('5', 64), 'synthetic', null, null, null),
    (v_res[7], 'disney_dcpvault', 'plm.dcp_property', 'zz2206:queued', 1, 'approved', null, 'synthetic', repeat('7', 64), 'synthetic', now(), 'contract', 'mapped'),
    (v_res[8], 'disney_dcpvault', 'plm.dcp_property', 'zz2206:queued', 2, 'pending', v_res[7], 'synthetic', repeat('8', 64), 'synthetic', null, null, null),
    (v_res[9], 'disney_dcpvault', 'plm.dcp_property', 'dcpvault:zz2206/conflict', 1, 'approved', null, 'synthetic', repeat('9', 64), 'synthetic', now(), 'contract', 'mapped'),
    (v_res[10], 'lucasfilm_dcpvault', 'plm.lucasfilm_dcp_property', 'dcpvault:zz2206/conflict', 1, 'approved', null, 'synthetic', repeat('a', 64), 'synthetic', now(), 'contract', 'mapped');
  insert into plm.dcp_opa_property_resolution_member (
    resolution_id, submission_source_system, submission_source_table, submission_source_id, licensed_property_id, member_ordinal
  ) values
    (v_res[1], 'disney_opa', 'plm.opa_property', '-2206001', -2206001, 1),
    (v_res[2], 'disney_opa', 'plm.opa_property', '-2206002', -2206002, 1),
    (v_res[3], 'disney_opa', 'plm.opa_property', '-2206001', -2206001, 1),
    (v_res[7], 'disney_opa', 'plm.opa_property', '-2206002', -2206002, 1),
    (v_res[9], 'disney_opa', 'plm.opa_property', '-2206001', -2206001, 1),
    (v_res[10], 'disney_opa', 'plm.opa_property', '-2206002', -2206002, 1);
  if not exists (select 1 from plm.dcp_opa_property_resolution where source_property_id = c_mickey) then
    insert into plm.dcp_opa_property_resolution (
      resolution_id, source_system, source_table, source_property_id, decision_version, approval_status,
      evidence_reference, evidence_sha256, decision_reason, approved_at, approved_by, creative_decision_state
    ) values (v_res[6], 'disney_dcpvault', 'plm.dcp_property', c_mickey, 1, 'approved', 'synthetic', repeat('6', 64), 'synthetic', now(), 'contract', 'mapped');
    insert into plm.dcp_opa_property_resolution_member (
      resolution_id, submission_source_system, submission_source_table, submission_source_id, licensed_property_id, member_ordinal
    ) values (v_res[6], 'disney_opa', 'plm.opa_property', '-2206003', -2206003, 1);
  end if;
  set constraints all immediate;

  insert into public.style_guide_files
    (id, root_label, relative_path, directory_path, filename, basename_no_ext, file_extension,
     normalized_name, property_folder, style_guide_folder, size_bytes, modified_at, is_active, thumbnail_url)
  select x.id, 'ZZ2206', x.path || x.file, x.path, x.file, split_part(x.file, '.', 1), 'jpg',
    lower(split_part(x.file, '.', 1)), 'Prop', 'Guide', 100, now(), x.active, 'https://example.invalid/1.jpg'
  from (values
    (v_f[1], 'Disney/G/', 'zz2206_one.jpg', true),
    (v_f[2], 'Disney/G/', 'zz2206_two.jpg', true),
    (v_f[3], 'Disney/G/', 'zz2206_three.jpg', true),
    (v_f[4], 'Disney/G/', 'zz2206_four.jpg', true),
    (v_f[5], 'Disney/G/', 'zz2206_five.jpg', true),
    (v_f[6], 'WB/G/', 'zz2206_one.jpg', true),
    (v_f[7], 'Disney/H/', 'zz2206_one.jpg', false),
    (v_f[8], 'Disney/G/', 'zz2206_six.jpg', true),
    (v_f[9], 'Disney/G/', 'zz2206_seven.jpg', true),
    (v_f[10], 'Disney/G/', 'zz2206_eight.jpg', true)
  ) x(id, path, file, active);

  -- One: the mapped name. Three: the same, without the Mickey entry (ruling 6.44).
  -- Seven: a pending proposal does not hide the approved decision.
  -- Nothing for: two assets that disagree, a same-named asset without a Property (six), copies
  -- of one DCP identity with different approved names (eight), a replaced decision, a pending one, another
  -- licensor's folder, and an inactive file.
  select string_agg(right(r.style_guide_file_id::text, 2) || '=' || r.property_name || '/' || r.source_system || '/' || right(r.resolution_id::text, 2), ' | '
                    order by r.style_guide_file_id, r.property_name)
    into v_got from public.popsg_file_official_properties(v_f) r;
  if v_got is distinct from
     '21=ZZ2206 Official One/disney_dcpvault/31 | 23=ZZ2206 Official One/disney_dcpvault/31 | 29=ZZ2206 Official Two/disney_dcpvault/37' then
    raise exception 'Unexpected official Properties: %', v_got;
  end if;

  -- Five has only a pending Disney proposal. Use the approved Marvel copy and its provenance.
  set constraints all deferred;
  insert into plm.dcp_opa_property_resolution (
    source_system, source_table, source_property_id, decision_version, approval_status,
    evidence_reference, evidence_sha256, decision_reason, approved_at, approved_by,
    creative_decision_state, contract_asserted_studio_code, contract_evidence_reference, contract_evidence_sha256
  ) values ('marvel_dcpvault', 'plm.marvel_dcp_property', 'dcpvault:zz2206/pending', 1, 'approved',
    'synthetic', repeat('b', 64), 'synthetic', now(), 'contract', 'mapped', 'marvel', 'synthetic', repeat('c', 64))
  returning resolution_id into v_mapping;
  insert into plm.dcp_opa_property_resolution_member (
    resolution_id, submission_source_system, submission_source_table, submission_source_id, licensed_property_id, member_ordinal
  ) values (v_mapping, 'disney_opa', 'plm.opa_property', '-2206001', -2206001, 1);
  set constraints all immediate;
  if not exists (
    select 1 from public.popsg_file_official_properties(array[v_f[5]]) r
    where r.property_name = 'ZZ2206 Official One' and r.source_system = 'marvel_dcpvault'
      and r.resolution_id = v_mapping
  ) then
    raise exception 'Expected the approved DCP sibling mapping';
  end if;

  -- Identical members cannot resolve conflicting signed studio assignments.
  set constraints all deferred;
  insert into plm.dcp_opa_property_resolution (
    source_system, source_table, source_property_id, decision_version, approval_status, supersedes_resolution_id,
    evidence_reference, evidence_sha256, decision_reason, approved_at, approved_by,
    creative_decision_state, contract_asserted_studio_code, contract_evidence_reference, contract_evidence_sha256
  ) values ('disney_dcpvault', 'plm.dcp_property', 'dcpvault:zz2206/pending', 2, 'approved', v_res[5],
    'synthetic', repeat('d', 64), 'synthetic', now(), 'contract', 'mapped', 'disney', 'synthetic', repeat('e', 64))
  returning resolution_id into v_mapping;
  insert into plm.dcp_opa_property_resolution_member (
    resolution_id, submission_source_system, submission_source_table, submission_source_id, licensed_property_id, member_ordinal
  ) values (v_mapping, 'disney_opa', 'plm.opa_property', '-2206001', -2206001, 1);
  set constraints all immediate;
  if exists (select 1 from public.popsg_file_official_properties(array[v_f[5]])) then
    raise exception 'Conflicting signed DCP studios must suppress the name';
  end if;
end
$t$;

rollback;
