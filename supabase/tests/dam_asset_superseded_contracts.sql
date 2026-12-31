-- #8696 (popdam3#2748): the Superseded label table and its four functions.
-- Run inside begin; ... rollback; by database-contract-tests. All values are invented.
do $t$
declare
  v_admin uuid := gen_random_uuid();
  v_plain uuid := gen_random_uuid();
  a uuid[] := array(select gen_random_uuid() from generate_series(1, 8));
  v_n int;
  v_cleared int;
  r record;
  v_before record;
  v_call text;
begin
  -- Signing up needs an invitation, and gives the new user an ordinary role.
  insert into public.invitations (email) values
    ('zz-superseded-admin@fixture.invalid'), ('zz-superseded-plain@fixture.invalid');
  insert into auth.users (id, email, raw_user_meta_data, raw_app_meta_data) values
    (v_admin, 'zz-superseded-admin@fixture.invalid', '{}', '{"provider":"email"}'),
    (v_plain, 'zz-superseded-plain@fixture.invalid', '{}', '{"provider":"email"}');
  insert into public.user_roles (user_id, role) values (v_admin, 'admin'::public.app_role)
  on conflict (user_id, role) do nothing;
  if not public.has_role(v_admin, 'admin'::public.app_role)
     or public.has_role(v_plain, 'admin'::public.app_role) then
    raise exception '#8696: the test needs one administrator and one ordinary user';
  end if;
  insert into public.assets (id, relative_path, filename, file_type, quick_hash, modified_at)
  select a[i], 'ZZ2748/f' || i || '.psd', 'f' || i || '.psd', 'psd', 'zz2748-' || i, now()
    from generate_series(1, 8) i;
  delete from public.admin_config where key = 'SUPERSEDED_LABEL_ENABLED';

  -- Shape and grants
  if not (select relrowsecurity from pg_class where oid = 'dam.asset_superseded'::regclass) then
    raise exception '#8696: row security is off';
  end if;
  if has_table_privilege('anon', 'dam.asset_superseded', 'select, insert, update, delete')
     or has_table_privilege('authenticated', 'dam.asset_superseded', 'select, insert, update, delete') then
    raise exception '#8696: a browser role has a direct grant on the table';
  end if;
  if has_function_privilege('anon', 'public.get_superseded_labels(uuid[])', 'execute')
     or has_function_privilege('anon', 'public.set_superseded_correction(uuid, boolean)', 'execute')
     or has_function_privilege('anon', 'public.list_computed_superseded(uuid, integer)', 'execute')
     or has_function_privilege('anon', 'public.apply_superseded_changes(jsonb, uuid[])', 'execute') then
    raise exception '#8696: an anonymous caller can execute a function';
  end if;

  -- The worker stores labels: 1 by name with a link, 2 and 4 by folder, 5 linked to 6.
  -- An id that is not a file is ignored; a newer file that does not exist leaves no link.
  set local role service_role;
  select * into r from public.apply_superseded_changes(jsonb_build_array(
    jsonb_build_object('asset_id', a[1], 'reason', 'name', 'newer_asset_id', a[3]),
    jsonb_build_object('asset_id', a[2], 'reason', 'folder', 'newer_asset_id', null),
    jsonb_build_object('asset_id', a[4], 'reason', 'folder', 'newer_asset_id', gen_random_uuid()),
    jsonb_build_object('asset_id', a[5], 'reason', 'name', 'newer_asset_id', a[6]),
    jsonb_build_object('asset_id', gen_random_uuid(), 'reason', 'name', 'newer_asset_id', a[3])), null);
  if r.set_count <> 4 or r.cleared_count <> 0 then
    raise exception '#8696: wrong counts after storing: %', r;
  end if;
  select count(*) into v_n from public.list_computed_superseded(null, 1000) l where l.asset_id = any (a);
  if v_n <> 4 then raise exception '#8696: list returned % of 4 rows', v_n; end if;
  if exists (select 1 from public.list_computed_superseded(null, 1000) l
              where l.asset_id = a[4] and l.newer_asset_id is not null) then
    raise exception '#8696: a link to a file that does not exist was stored';
  end if;
  -- Paging by id
  if (select count(*) from public.list_computed_superseded(null, 1)) <> 1
     or exists (select 1 from public.list_computed_superseded(a[1], 1000) l where l.asset_id <= a[1]) then
    raise exception '#8696: paging by id is wrong';
  end if;
  reset role;

  -- service functions refused, and the table refused, for an ordinary signed-in user
  perform set_config('request.jwt.claims', json_build_object('sub', v_plain::text, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', v_plain::text, true);
  set local role authenticated;
  foreach v_call in array array[
    'select count(*) from dam.asset_superseded',
    'select count(*) from public.list_computed_superseded(null, 10)',
    'select count(*) from public.apply_superseded_changes(''[]''::jsonb, null)']
  loop
    begin
      execute v_call;
      raise exception '#8696: service functions refused: a signed-in user could run: %', v_call;
    exception when insufficient_privilege then null;
    end;
  end loop;

  -- correction refused: an ordinary user calls the function directly
  begin
    perform public.set_superseded_correction(a[1], false);
    raise exception '#8696: correction refused: an ordinary user saved one';
  exception when insufficient_privilege then null;
  end;

  -- The setting absent, then present but not exactly true
  if exists (select 1 from public.get_superseded_labels(a)) then
    raise exception '#8696: labels returned while the setting is absent';
  end if;
  reset role;
  foreach v_call in array array['false', '"true"', '1', '{"enabled": true}', 'null'] loop
    insert into public.admin_config (key, value) values ('SUPERSEDED_LABEL_ENABLED', v_call::jsonb)
    on conflict (key) do update set value = excluded.value;
    set local role authenticated;
    if exists (select 1 from public.get_superseded_labels(a)) then
      raise exception '#8696: labels returned while the setting is %', v_call;
    end if;
    reset role;
  end loop;
  update public.admin_config set value = 'true'::jsonb where key = 'SUPERSEDED_LABEL_ENABLED';

  -- The setting true: a signed-in user reads through the function; unlabelled files have no row
  set local role authenticated;
  select count(*) into v_n from public.get_superseded_labels(a);
  if v_n <> 4 then raise exception '#8696: % labels returned, expected 4', v_n; end if;
  select * into r from public.get_superseded_labels(array[a[1]]);
  if r.superseded is not true or r.reason is distinct from 'name'
     or r.newer_asset_id is distinct from a[3] or r.corrected is not false then
    raise exception '#8696: wrong label by name: %', r;
  end if;
  select * into r from public.get_superseded_labels(array[a[2]]);
  if r.superseded is not true or r.reason is distinct from 'folder' or r.newer_asset_id is not null then
    raise exception '#8696: wrong label by folder: %', r;
  end if;

  -- label request limits: null, empty, 1000, more than 1000
  if exists (select 1 from public.get_superseded_labels(null))
     or exists (select 1 from public.get_superseded_labels('{}')) then
    raise exception '#8696: label request limits: no ids returned a row';
  end if;
  perform public.get_superseded_labels(array(select gen_random_uuid() from generate_series(1, 1000)));
  begin
    perform public.get_superseded_labels(array(select gen_random_uuid() from generate_series(1, 1001)));
    raise exception '#8696: label request limits: 1001 ids were accepted';
  exception when invalid_parameter_value then null;
  end;
  reset role;

  -- An administrator corrects: 1 is not superseded; 7, never computed, is
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin::text, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', v_admin::text, true);
  set local role authenticated;
  perform public.set_superseded_correction(a[1], false);
  perform public.set_superseded_correction(a[7], true);
  select * into r from public.get_superseded_labels(array[a[1]]);
  if r.superseded is not false or r.corrected is not true then
    raise exception '#8696: "not superseded" was not kept: %', r;
  end if;
  select * into r from public.get_superseded_labels(array[a[7]]);
  if r.superseded is not true or r.corrected is not true or r.reason is not null then
    raise exception '#8696: "superseded" was not kept: %', r;
  end if;
  begin
    perform public.set_superseded_correction(gen_random_uuid(), true);
    raise exception '#8696: a correction on an unknown file was accepted';
  exception when no_data_found then null;
  end;
  reset role;
  select correction, corrected_by, corrected_at into v_before from dam.asset_superseded where asset_id = a[1];
  if v_before.corrected_by is distinct from v_admin or v_before.corrected_at is null then
    raise exception '#8696: who corrected, and when, was not saved';
  end if;

  -- The worker leaves a correction as it was: storing again, then clearing
  set local role service_role;
  perform public.apply_superseded_changes(jsonb_build_array(
    jsonb_build_object('asset_id', a[1], 'reason', 'folder'),
    jsonb_build_object('asset_id', a[7], 'reason', 'name', 'newer_asset_id', a[8])), null);
  reset role;
  if not exists (select 1 from dam.asset_superseded s where s.asset_id = a[1] and s.computed_reason = 'folder'
                    and (s.correction, s.corrected_by, s.corrected_at) is not distinct from
                        (v_before.correction, v_before.corrected_by, v_before.corrected_at)) then
    raise exception '#8696: storing a computed label changed the correction';
  end if;
  set local role service_role;
  select c.cleared_count into v_cleared
    from public.apply_superseded_changes('[]'::jsonb, array[a[1], a[2], a[3], a[7]]) c;
  reset role;
  if v_cleared <> 3 then raise exception '#8696: cleared count is %, expected 3', v_cleared; end if;
  if not exists (select 1 from dam.asset_superseded s where s.asset_id = a[1] and s.computed_reason is null
                    and s.computed_at is null and s.newer_asset_id is null
                    and (s.correction, s.corrected_by, s.corrected_at) is not distinct from
                        (v_before.correction, v_before.corrected_by, v_before.corrected_at)) then
    raise exception '#8696: clearing a corrected row lost or changed the correction';
  end if;
  if exists (select 1 from dam.asset_superseded s where s.asset_id = a[2]) then
    raise exception '#8696: clearing an uncorrected row kept it';
  end if;

  -- Removing a correction: the empty row goes, a computed one stays
  set local role authenticated;
  perform public.set_superseded_correction(a[1], null);
  perform public.set_superseded_correction(a[4], false);
  perform public.set_superseded_correction(a[4], null);
  reset role;
  if exists (select 1 from dam.asset_superseded s where s.asset_id = a[1]) then
    raise exception '#8696: a row with neither a reason nor a correction was kept';
  end if;
  if not exists (select 1 from dam.asset_superseded s where s.asset_id = a[4]
                    and s.computed_reason = 'folder' and s.correction is null and s.corrected_by is null) then
    raise exception '#8696: removing a correction did not restore the computed label';
  end if;

  -- Bad requests from the worker are refused whole
  set local role service_role;
  begin
    perform public.apply_superseded_changes('[]'::jsonb, array(select gen_random_uuid() from generate_series(1, 501)));
    raise exception '#8696: 501 changes were accepted';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.apply_superseded_changes(jsonb_build_array(jsonb_build_object('asset_id', a[8], 'reason', 'other')), null);
    raise exception '#8696: an unknown reason was accepted';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.apply_superseded_changes(jsonb_build_array(jsonb_build_object('asset_id', a[8], 'reason', 'name')), array[a[8]]);
    raise exception '#8696: a file both set and cleared was accepted';
  exception when invalid_parameter_value then null;
  end;
  reset role;

  -- label request limits: a file marked deleted is not returned
  update public.assets set is_deleted = true where id = a[4];
  set local role authenticated;
  if exists (select 1 from public.get_superseded_labels(array[a[4]])) then
    raise exception '#8696: label request limits: a deleted file was returned';
  end if;
  reset role;

  -- #8699: a newer file marked deleted gives an empty link, read or stored; the label stays
  update public.assets set is_deleted = true where id = a[6];
  set local role authenticated;
  select * into r from public.get_superseded_labels(array[a[5]]);
  if r.superseded is not true or r.reason is distinct from 'name' or r.newer_asset_id is not null then
    raise exception '#8699: reading a label whose newer file is deleted: %', r;
  end if;
  reset role;
  set local role service_role;
  perform public.apply_superseded_changes(jsonb_build_array(
    jsonb_build_object('asset_id', a[8], 'reason', 'name', 'newer_asset_id', a[6])), null);
  reset role;
  if not exists (select 1 from dam.asset_superseded s where s.asset_id = a[8]
                    and s.computed_reason = 'name' and s.newer_asset_id is null) then
    raise exception '#8699: a link to a deleted newer file was stored, or the label was lost';
  end if;
  -- The link comes back when the newer file does
  update public.assets set is_deleted = false where id = a[6];
  set local role authenticated;
  select * into r from public.get_superseded_labels(array[a[5]]);
  if r.superseded is not true or r.newer_asset_id is distinct from a[6] then
    raise exception '#8699: the link to a restored newer file is missing: %', r;
  end if;
  reset role;

  -- A deleted newer file only empties the link; a deleted file takes its row along
  delete from public.assets where id = a[6];
  if not exists (select 1 from dam.asset_superseded s where s.asset_id = a[5]
                    and s.computed_reason = 'name' and s.newer_asset_id is null) then
    raise exception '#8696: deleting the newer file did more than empty the link';
  end if;
  delete from public.assets where id = a[5];
  if exists (select 1 from dam.asset_superseded s where s.asset_id = a[5]) then
    raise exception '#8696: a deleted file left its row behind';
  end if;
end
$t$;
