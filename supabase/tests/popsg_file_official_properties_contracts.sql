-- popdam3#2206: public.popsg_file_official_properties(uuid[]) contracts, and the tag
-- source that a deterministic re-tag leaves alone. Synthetic rows only; rolled back at end.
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
    '22060000-0000-4000-8000-000000000015', '22060000-0000-4000-8000-000000000016'];
  v_f uuid[] := array[
    '22060000-0000-4000-8000-000000000021', '22060000-0000-4000-8000-000000000022',
    '22060000-0000-4000-8000-000000000023', '22060000-0000-4000-8000-000000000024',
    '22060000-0000-4000-8000-000000000025', '22060000-0000-4000-8000-000000000026',
    '22060000-0000-4000-8000-000000000027'];
  v_res uuid[] := array[
    '22060000-0000-4000-8000-000000000031', '22060000-0000-4000-8000-000000000032',
    '22060000-0000-4000-8000-000000000033', '22060000-0000-4000-8000-000000000034',
    '22060000-0000-4000-8000-000000000035', '22060000-0000-4000-8000-000000000036'];
  v_got text;
  v_kept uuid;
  v_old uuid;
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

  -- Creative side: six assets under five names ("two" is used by two different assets).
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
    (v_a[6], 'disney_dcpvault', '/zz2206/a/ZZ2206_Five.ai', v_sg, 'ZZ2206_Five.ai');
  insert into plm.dcp_asset_crawl (crawl_id, dcp_asset_id, observed_row_hash)
  select v_crawl, a, repeat('0', 64) from unnest(v_a) a;
  insert into plm.dcp_metadata_run (
    metadata_run_id, source_crawl_id, captured_on, endpoint_suffix, crawler_version,
    captured_by, private_source_commit, assets_expected, status, started_at
  ) values (
    v_meta, v_crawl, '2026-12-25', '/zz2206', 'test-1', 'contract-test', repeat('0', 40), 6, 'running', now()
  );
  insert into plm.dcp_metadata_asset (
    metadata_run_id, source_crawl_id, dcp_asset_id, fetch_status, retrieved_at, source_hash, raw_metadata
  ) select v_meta, v_crawl, a, 'success', now(), repeat('a', 64), '{}'::jsonb from unnest(v_a) a;

  insert into plm.dcp_property (source_system, source_id)
  select 'disney_dcpvault', s from unnest(array['zz2206:p1', 'zz2206:p2', 'zz2206:old', 'zz2206:pending', c_mickey]) s
  where not exists (select 1 from plm.dcp_property p where p.source_id = s);
  insert into plm.dcp_asset_property_observation (metadata_run_id, dcp_asset_id, dcp_property_id, fetch_status)
  select v_meta, x.asset, p.id, 'success'
  from (values
    (v_a[1], 'zz2206:p1'), (v_a[2], 'zz2206:p1'), (v_a[3], 'zz2206:p2'),
    (v_a[4], 'zz2206:p1'), (v_a[4], c_mickey), (v_a[5], 'zz2206:old'), (v_a[6], 'zz2206:pending')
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
    (v_res[5], 'disney_dcpvault', 'plm.dcp_property', 'zz2206:pending', 1, 'pending', null, 'synthetic', repeat('5', 64), 'synthetic', null, null, null);
  insert into plm.dcp_opa_property_resolution_member (
    resolution_id, submission_source_system, submission_source_table, submission_source_id, licensed_property_id, member_ordinal
  ) values
    (v_res[1], 'disney_opa', 'plm.opa_property', '-2206001', -2206001, 1),
    (v_res[2], 'disney_opa', 'plm.opa_property', '-2206002', -2206002, 1),
    (v_res[3], 'disney_opa', 'plm.opa_property', '-2206001', -2206001, 1);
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
    (v_f[7], 'Disney/H/', 'zz2206_one.jpg', false)
  ) x(id, path, file, active);

  -- One: the mapped name. Three: the same, without the Mickey entry (ruling 6.44).
  -- Nothing for: two assets that disagree, a replaced decision, a pending one, another
  -- licensor's folder, and an inactive file.
  select string_agg(right(r.style_guide_file_id::text, 2) || '=' || r.property_name || '/' || r.source_system, ' | '
                    order by r.style_guide_file_id, r.property_name)
    into v_got from public.popsg_file_official_properties(v_f) r;
  if v_got is distinct from
     '21=ZZ2206 Official One/disney_dcpvault | 23=ZZ2206 Official One/disney_dcpvault' then
    raise exception 'Unexpected official Properties: %', v_got;
  end if;

  -- A tag stored as cross_reference outlives a deterministic re-tag; a folder tag does not.
  insert into public.style_guide_tags (tag, normalized_tag, facet, display_name, is_system)
  values ('zz2206 kept', 'zz2206 kept', 'property', 'ZZ2206 Kept', true) returning id into v_kept;
  insert into public.style_guide_tags (tag, normalized_tag, facet, display_name, is_system)
  values ('zz2206 old', 'zz2206 old', 'property', 'ZZ2206 Old', true) returning id into v_old;
  insert into public.style_guide_file_tags
    (style_guide_file_id, tag_id, source, facet, confidence, status, evidence, inherited, rule_version)
  values
    (v_f[1], v_kept, 'cross_reference', 'property', 0.9, 'accepted', '{}'::jsonb, true, 'kept-zz2206'),
    (v_f[1], v_old, 'path', 'property', 0.9, 'accepted', '{}'::jsonb, true, 'deterministic-v2');
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform public.replace_style_guide_deterministic_tags(v_f[1], '[]'::jsonb, 'zz2206', 'deterministic-v2');
  if not exists (select 1 from public.style_guide_file_tags where style_guide_file_id = v_f[1] and tag_id = v_kept)
     or exists (select 1 from public.style_guide_file_tags where style_guide_file_id = v_f[1] and tag_id = v_old) then
    raise exception 'A re-tag must keep cross_reference tags and replace path tags';
  end if;
end
$t$;

rollback;
