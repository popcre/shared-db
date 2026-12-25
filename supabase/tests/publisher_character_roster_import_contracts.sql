-- popcre/shared-db#8188: synthetic contract tests for api.import_publisher_character_roster(jsonb).
begin;
set local search_path = pg_catalog, public, extensions;

do $test$
declare
  v_lic_a uuid;
  v_lic_b uuid;
  v_lic_no_cl uuid;
  v_ch_existing uuid;
  v_now timestamptz := clock_timestamp();
  v_pkt jsonb;
  v_res jsonb;
  v_failed boolean;
begin
  -- 1. Privilege and security definer checks.
  if not (select prosecdef from pg_proc where oid = 'api.import_publisher_character_roster(jsonb)'::regprocedure)
     or has_function_privilege('anon', 'api.import_publisher_character_roster(jsonb)', 'execute')
     or has_function_privilege('authenticated', 'api.import_publisher_character_roster(jsonb)', 'execute')
     or not has_function_privilege('service_role', 'api.import_publisher_character_roster(jsonb)', 'execute') then
    raise exception '#8188: wrong security/privileges on api.import_publisher_character_roster(jsonb)';
  end if;

  -- 2. Synthetic licensors: A (active + ColdLion), B (inactive + ColdLion), C (active, no ColdLion).
  insert into plm.licensing_write_authorization (
    backend_pid, transaction_id, target_table, write_kind, plan_id, plan_hash,
    actor, protected_columns, expires_at
  ) values (
    pg_backend_pid(), txid_current(), 'core.licensor', 'licensing_review_create',
    '81880000-0000-4000-8000-000000000001', repeat('b', 64),
    'shared-db-8188 synthetic contract', array['name','code','status'],
    clock_timestamp() + interval '1 minute'
  );
  insert into core.licensor (name, code, status) values ('ZQ8188 Licensor A', 'ZQ8188A', 'active') returning id into v_lic_a;

  insert into plm.licensing_write_authorization (
    backend_pid, transaction_id, target_table, write_kind, plan_id, plan_hash,
    actor, protected_columns, expires_at
  ) values (
    pg_backend_pid(), txid_current(), 'core.licensor', 'licensing_review_create',
    '81880000-0000-4000-8000-000000000002', repeat('b', 64),
    'shared-db-8188 synthetic contract', array['name','code','status'],
    clock_timestamp() + interval '1 minute'
  );
  insert into core.licensor (name, code, status) values ('ZQ8188 Licensor B', 'ZQ8188B', 'inactive') returning id into v_lic_b;

  insert into plm.licensing_write_authorization (
    backend_pid, transaction_id, target_table, write_kind, plan_id, plan_hash,
    actor, protected_columns, expires_at
  ) values (
    pg_backend_pid(), txid_current(), 'core.licensor', 'licensing_review_create',
    '81880000-0000-4000-8000-000000000003', repeat('b', 64),
    'shared-db-8188 synthetic contract', array['name','code','status'],
    clock_timestamp() + interval '1 minute'
  );
  insert into core.licensor (name, code, status) values ('ZQ8188 Licensor C', 'ZQ8188C', 'active') returning id into v_lic_no_cl;

  insert into core.taxonomy_source_ref (
    entity_schema, entity_table, entity_id,
    source_system, source_table, source_id, source_code, source_name,
    confidence, first_seen_at, last_seen_at
  ) values
    ('core', 'licensor', v_lic_a, 'coldlion', 'fixture', 'zq8188a-cl', 'ZQ8188A', 'ZQ8188 Licensor A', 'verified'::app.source_confidence, v_now, v_now),
    ('core', 'licensor', v_lic_b, 'coldlion', 'fixture', 'zq8188b-cl', 'ZQ8188B', 'ZQ8188 Licensor B', 'verified'::app.source_confidence, v_now, v_now);

  -- 3. Active ColdLion-witnessed licensor load + exact timestamps + idempotent replay.
  v_pkt := jsonb_build_object(
    'licensor_code', 'ZQ8188A',
    'source_system', 'primary_publisher',
    'source_table', 'publisher_character_roster',
    'source_url', 'https://example.invalid/zq8188a',
    'capture_sha256', repeat('1', 64),
    'captured_at', '2026-12-25T10:00:00Z',
    'expected_count', 2,
    'characters', jsonb_build_array(
      jsonb_build_object('name', 'ZQ8188 Hero One', 'source_id', 'https://example.invalid/zq8188a#one'),
      jsonb_build_object('name', 'ZQ8188 Hero Two', 'source_id', 'https://example.invalid/zq8188a#two')
    )
  );
  v_res := api.import_publisher_character_roster(v_pkt);
  if (v_res->>'inserted_count')::integer <> 2
     or (v_res->>'existing_count')::integer <> 0
     or (v_res->>'total_characters')::integer <> 2 then
    raise exception '#8188: unexpected initial load receipt: %', v_res;
  end if;

  if (select count(*) from core.taxonomy_source_ref r
      where r.source_system = 'primary_publisher'
        and r.source_table = 'publisher_character_roster'
        and r.source_licensor_id = v_lic_a
        and r.first_seen_at is not null
        and r.last_seen_at is not null) <> 2 then
    raise exception '#8188: expected 2 source refs with non-null first_seen_at/last_seen_at';
  end if;

  v_res := api.import_publisher_character_roster(v_pkt);
  if (v_res->>'inserted_count')::integer <> 0
     or (v_res->>'existing_count')::integer <> 2
     or (v_res->>'total_characters')::integer <> 2 then
    raise exception '#8188: replay was not idempotent: %', v_res;
  end if;

  -- 4. Inactive ColdLion-witnessed licensor is accepted.
  v_res := api.import_publisher_character_roster(jsonb_build_object(
    'licensor_code', 'ZQ8188B',
    'source_system', 'primary_publisher',
    'source_table', 'publisher_character_roster',
    'source_url', 'https://example.invalid/zq8188b',
    'capture_sha256', repeat('2', 64),
    'captured_at', '2026-12-25T10:00:00Z',
    'expected_count', 1,
    'characters', jsonb_build_array(
      jsonb_build_object('name', 'ZQ8188 Inactive Hero', 'source_id', 'https://example.invalid/zq8188b#one')
    )
  ));
  if (v_res->>'inserted_count')::integer <> 1 then
    raise exception '#8188: inactive ColdLion-witnessed licensor failed: %', v_res;
  end if;

  -- 5. Licensor without ColdLion witness is refused.
  v_failed := false;
  begin
    perform api.import_publisher_character_roster(jsonb_build_object(
      'licensor_code', 'ZQ8188C',
      'source_system', 'primary_publisher',
      'source_table', 'publisher_character_roster',
      'source_url', 'https://example.invalid/zq8188c',
      'capture_sha256', repeat('3', 64),
      'captured_at', '2026-12-25T10:00:00Z',
      'expected_count', 1,
      'characters', jsonb_build_array(
        jsonb_build_object('name', 'ZQ8188 Unwitnessed', 'source_id', 'https://example.invalid/zq8188c#one')
      )
    ));
  exception when data_exception then
    v_failed := true;
  end;
  if not v_failed then
    raise exception '#8188: unwitnessed licensor should have been refused';
  end if;

  -- 6. Duplicate normalized names inside a packet are refused.
  v_failed := false;
  begin
    perform api.import_publisher_character_roster(jsonb_build_object(
      'licensor_code', 'ZQ8188A',
      'source_system', 'primary_publisher',
      'source_table', 'publisher_character_roster',
      'source_url', 'https://example.invalid/zq8188a-dup',
      'capture_sha256', repeat('4', 64),
      'captured_at', '2026-12-25T10:00:00Z',
      'expected_count', 2,
      'characters', jsonb_build_array(
        jsonb_build_object('name', 'ZQ8188 Dup-Hero', 'source_id', 'https://example.invalid/zq8188a#dup1'),
        jsonb_build_object('name', 'ZQ8188 Dup Hero', 'source_id', 'https://example.invalid/zq8188a#dup2')
      )
    ));
  exception when data_exception then
    v_failed := true;
  end;
  if not v_failed then
    raise exception '#8188: duplicate normalized names should have been refused';
  end if;

  -- 7. Conflict with existing inactive character refuses entire packet without changes.
  insert into core.character (licensor_id, name, status)
  values (v_lic_a, 'ZQ8188 Existing Hero', 'inactive'::app.entity_status)
  returning id into v_ch_existing;

  v_failed := false;
  begin
    perform api.import_publisher_character_roster(jsonb_build_object(
      'licensor_code', 'ZQ8188A',
      'source_system', 'primary_publisher',
      'source_table', 'publisher_character_roster',
      'source_url', 'https://example.invalid/zq8188a-conf',
      'capture_sha256', repeat('5', 64),
      'captured_at', '2026-12-25T10:00:00Z',
      'expected_count', 2,
      'characters', jsonb_build_array(
        jsonb_build_object('name', 'ZQ8188 Fresh Uninserted', 'source_id', 'https://example.invalid/zq8188a#a-fresh'),
        jsonb_build_object('name', 'ZQ8188-Existing-Hero', 'source_id', 'https://example.invalid/zq8188a#z-existing')
      )
    ));
  exception when unique_violation then
    v_failed := true;
  end;
  if not v_failed then
    raise exception '#8188: conflicting existing character should have refused packet';
  end if;
  if exists (select 1 from core.character where licensor_id = v_lic_a and name = 'ZQ8188 Fresh Uninserted') then
    raise exception '#8188: conflicting packet partially inserted a row';
  end if;
  if (select status::text from core.character where id = v_ch_existing) <> 'inactive' then
    raise exception '#8188: conflicting packet modified existing character';
  end if;

  -- 8. Conflict with character_alias refuses packet.
  insert into core.character_alias (character_id, licensor_id, alias, source_system, source_id)
  values (v_ch_existing, v_lic_a, 'ZQ8188 Alias Match', 'wb_starlabs', 'zq8188-alias-1');

  v_failed := false;
  begin
    perform api.import_publisher_character_roster(jsonb_build_object(
      'licensor_code', 'ZQ8188A',
      'source_system', 'primary_publisher',
      'source_table', 'publisher_character_roster',
      'source_url', 'https://example.invalid/zq8188a-alias',
      'capture_sha256', repeat('6', 64),
      'captured_at', '2026-12-25T10:00:00Z',
      'expected_count', 1,
      'characters', jsonb_build_array(
        jsonb_build_object('name', 'ZQ8188 Alias-Match', 'source_id', 'https://example.invalid/zq8188a#alias')
      )
    ));
  exception when unique_violation then
    v_failed := true;
  end;
  if not v_failed then
    raise exception '#8188: alias conflict should have refused packet';
  end if;
end $test$;

rollback;
