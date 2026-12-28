-- u2giants/popdam3#2293: a cover a person chose survives every automatic path, and a
-- group whose chosen file is deleted or moved gets a cover by the automatic order.
begin;
set local search_path = pg_catalog, public, extensions;

do $test$
declare
  g uuid;
  g_auto uuid;
  g_other uuid;
  g_empty uuid;
  g_stale uuid;
  old_stamp timestamptz := '2000-01-01 00:00:00+00';
  writes int;
  best uuid;
  chosen uuid;
  spare uuid;
  auto_best uuid;
  person uuid := gen_random_uuid();
  r record;
begin
  insert into public.style_groups (sku, folder_path) values ('ZZ2293G', '/zz2293/g') returning id into g;
  insert into public.style_groups (sku, folder_path) values ('ZZ2293A', '/zz2293/a') returning id into g_auto;
  insert into public.style_groups (sku, folder_path) values ('ZZ2293O', '/zz2293/o') returning id into g_other;

  -- Empty covers compare null-safely. A stale cached thumbnail is a real change
  -- even when both the stored and computed primary asset are null.
  insert into public.style_groups (sku, folder_path, updated_at)
    values ('ZZ8411EMPTY', '/contract/empty', old_stamp) returning id into g_empty;
  insert into public.style_groups (sku, folder_path, updated_at, primary_thumbnail_url)
    values ('ZZ8411STALE', '/contract/stale', old_stamp, 'https://example.invalid/stale.png') returning id into g_stale;
  writes := public.refresh_style_group_primaries(array[g_empty, g_stale]);
  if writes <> 1
     or (select updated_at from public.style_groups where id = g_empty) is distinct from old_stamp
     or not exists (
       select 1 from public.style_groups
       where id = g_stale and primary_thumbnail_url is null and updated_at > old_stamp
     ) then
    raise exception 'the cover refresh must save exactly the changed row and preserve the unchanged timestamp';
  end if;
  if public.refresh_style_group_primaries(array[g_empty, g_stale]) <> 0 then
    raise exception 'a consecutive cover refresh must write zero rows';
  end if;

  insert into public.assets (filename, relative_path, file_type, quick_hash, modified_at, thumbnail_url, style_group_id)
    values ('ZZ2293 3-4 front.psd', 'zz2293/g/best.psd', 'psd', 'zz2293b', now(), 'https://example.invalid/best.png', g)
    returning id into best;
  insert into public.assets (filename, relative_path, file_type, quick_hash, modified_at, thumbnail_url, style_group_id)
    values ('ZZ2293 art.psd', 'zz2293/g/chosen.psd', 'psd', 'zz2293c', now(), 'https://example.invalid/chosen.png', g)
    returning id into chosen;
  insert into public.assets (filename, relative_path, file_type, quick_hash, modified_at, thumbnail_url, style_group_id)
    values ('ZZ2293 packaging.psd', 'zz2293/g/spare.psd', 'psd', 'zz2293s', now(), 'https://example.invalid/spare.png', g)
    returning id into spare;
  insert into public.assets (filename, relative_path, file_type, quick_hash, modified_at, thumbnail_url, style_group_id)
    values ('ZZ2293 plain.psd', 'zz2293/a/plain.psd', 'psd', 'zz2293p', now(), 'https://example.invalid/plain.png', g_auto);
  insert into public.assets (filename, relative_path, file_type, quick_hash, modified_at, thumbnail_url, style_group_id)
    values ('ZZ2293 mockup.psd', 'zz2293/a/mockup.psd', 'psd', 'zz2293m', now(), 'https://example.invalid/mockup.png', g_auto)
    returning id into auto_best;

  perform public.refresh_style_group_primaries(array[g, g_auto]);
  if (select primary_asset_id from public.style_groups where id = g) is distinct from best then
    raise exception 'without a choice the automatic order decides';
  end if;

  -- A person chooses another file.
  perform set_config('request.jwt.claims', json_build_object('sub', person, 'role', 'authenticated')::text, true);
  perform set_config('request.jwt.claim.sub', person::text, true);
  perform public.set_style_group_cover(g, chosen);
  perform set_config('request.jwt.claims', null, true);
  perform set_config('request.jwt.claim.sub', null, true);
  select primary_asset_id, chosen_cover_asset_id into r from public.style_groups where id = g;
  if r.primary_asset_id is distinct from chosen or r.chosen_cover_asset_id is distinct from chosen then
    raise exception 'set_style_group_cover must set and record the choice';
  end if;

  -- The picker itself, which a finished render calls.
  perform public.refresh_style_group_primaries(array[g, g_auto]);
  if (select primary_asset_id from public.style_groups where id = g) is distinct from chosen then
    raise exception 'the picker replaced a chosen cover';
  end if;
  if (select primary_asset_id from public.style_groups where id = g_auto) is distinct from auto_best then
    raise exception 'a group without a choice must keep the automatic order';
  end if;

  -- The stats walk shared by the nightly rebuild and Reconcile Stats, starting just
  -- before this group. The rows get a wrong cover first, so a walk that missed them fails.
  update public.style_groups set primary_asset_id = spare where id = g;
  perform public.reconcile_style_group_stats_batch(
    (select sg.id from public.style_groups sg where sg.id < g order by sg.id desc limit 1), 1, 'primaries');
  if (select primary_asset_id from public.style_groups where id = g) is distinct from chosen then
    raise exception 'the stats walk must keep a chosen cover';
  end if;

  -- Another file is permanently deleted.
  delete from public.assets where id = spare;
  if (select primary_asset_id from public.style_groups where id = g) is distinct from chosen then
    raise exception 'deleting another file replaced a chosen cover';
  end if;

  -- Another file gets a new thumbnail, and so does the chosen one.
  update public.assets set thumbnail_url = null where id = best;
  update public.assets set thumbnail_url = 'https://example.invalid/best2.png' where id = best;
  update public.assets set thumbnail_url = 'https://example.invalid/chosen2.png' where id = chosen;
  select primary_asset_id, primary_thumbnail_url into r from public.style_groups where id = g;
  if r.primary_asset_id is distinct from chosen
     or r.primary_thumbnail_url is distinct from 'https://example.invalid/chosen2.png' then
    raise exception 'a new thumbnail must refresh, not replace, a chosen cover';
  end if;

  -- The chosen file moves to another group.
  update public.assets set style_group_id = g_other where id = chosen;
  perform public.refresh_style_group_primaries(array[g, g_other]);
  if (select primary_asset_id from public.style_groups where id = g) is distinct from best then
    raise exception 'a group must get a new cover when its chosen file moves away';
  end if;

  -- It comes back, as every file does during a full rebuild.
  update public.assets set style_group_id = g where id = chosen;
  perform public.refresh_style_group_primaries(array[g]);
  if (select primary_asset_id from public.style_groups where id = g) is distinct from chosen then
    raise exception 'a chosen cover must survive a rebuild that regroups its file';
  end if;

  -- The chosen file is marked deleted: a new cover is picked at once.
  update public.assets set is_deleted = true where id = chosen;
  if (select primary_asset_id from public.style_groups where id = g) is distinct from best then
    raise exception 'a group must get a new cover when its chosen file is deleted';
  end if;

  -- It is permanently deleted: nothing points at it any more.
  delete from public.assets where id = chosen;
  select primary_asset_id, chosen_cover_asset_id into r from public.style_groups where id = g;
  if r.primary_asset_id is distinct from best or r.chosen_cover_asset_id is not null then
    raise exception 'a permanently deleted choice must be cleared';
  end if;

  -- The last file goes: the group has no cover.
  delete from public.assets where id = best;
  if (select primary_asset_id from public.style_groups where id = g) is not null then
    raise exception 'an empty group must have no cover';
  end if;
end;
$test$;

rollback;
