-- popcre/shared-db#8214. Synthetic rows only; every change rolls back.
BEGIN;

DO $test$
DECLARE
  base_cursor uuid := 'ffffffff-ffff-4fff-8fff-ffffffffffb0';
  own uuid := 'ffffffff-ffff-4fff-8fff-ffffffffffb5';
  stray_first uuid := 'ffffffff-ffff-4fff-8fff-ffffffffffb1';
  stray_last uuid := 'ffffffff-ffff-4fff-8fff-ffffffffffb9';
  longer uuid := 'ffffffff-ffff-4fff-8fff-ffffffffffba';
  only_stray uuid := 'ffffffff-ffff-4fff-8fff-ffffffffffb3';
  g uuid;
  r record;
  three_arg boolean;
BEGIN
  IF EXISTS (SELECT 1 FROM public.assets WHERE NOT is_deleted AND id > base_cursor) THEN
    RAISE EXCEPTION 'SETUP: existing rows overlap stray-file fixture UUID range';
  END IF;

  INSERT INTO public.assets (id, filename, relative_path, file_type, quick_hash, modified_at, is_deleted, sku, mg01_code, mg01_name)
  VALUES
    (stray_first, 'b.png', 'contract/AAA8214AA/b.png', 'png', '8214-b', now(), false, 'BBB8214BB', 'B', 'other'),
    (own, 'a.png', 'contract/AAA8214AA/a.png', 'png', '8214-a', now(), false, 'AAA8214AA', 'A', 'own'),
    (only_stray, 'd.png', 'contract/DDD8214DD/d.png', 'png', '8214-d', now(), false, 'BBB8214BB', 'B', 'other');

  -- A new group prefers its own file over a stray one with a lower id. A group with
  -- nothing but a stray file is still created with that file's details, as before.
  PERFORM public.rebuild_style_groups_batch(base_cursor, 100);
  SELECT style_group_id INTO g FROM public.assets WHERE id = own;
  IF (SELECT mg01_code FROM public.style_groups WHERE id = g) IS DISTINCT FROM 'A' THEN
    RAISE EXCEPTION 'CONTRACT: a new group took its details from a file named for another style';
  END IF;
  IF (SELECT style_group_id FROM public.assets WHERE id = stray_first) IS DISTINCT FROM g THEN
    RAISE EXCEPTION 'CONTRACT: a stray file lost its place in the folder''s group';
  END IF;
  IF (SELECT sg.mg01_code FROM public.assets a JOIN public.style_groups sg ON sg.id = a.style_group_id WHERE a.id = only_stray) IS DISTINCT FROM 'B' THEN
    RAISE EXCEPTION 'CONTRACT: a new group holding only a stray file was not created with its details';
  END IF;

  -- A stray file alone in a later batch joins the existing group and changes nothing.
  INSERT INTO public.assets (id, filename, relative_path, file_type, quick_hash, modified_at, is_deleted, sku, mg01_code, mg01_name)
  VALUES (stray_last, 'c.png', 'contract/AAA8214AA/c.png', 'png', '8214-c', now(), false, 'BBB8214BB', 'B', 'other');
  FOREACH three_arg IN ARRAY array[false, true] LOOP
    UPDATE public.assets SET style_group_id = NULL WHERE id = stray_last;
    IF three_arg THEN
      SELECT groups_created, assets_assigned INTO r FROM public.rebuild_style_groups_batch(own, 1, NULL::timestamptz);
    ELSE
      SELECT groups_created, assets_assigned INTO r FROM public.rebuild_style_groups_batch(own, 1);
    END IF;
    IF r.groups_created <> 0 OR r.assets_assigned <> 1
       OR (SELECT style_group_id FROM public.assets WHERE id = stray_last) IS DISTINCT FROM g
       OR (SELECT mg01_code FROM public.style_groups WHERE id = g) IS DISTINCT FROM 'A' THEN
      RAISE EXCEPTION 'CONTRACT: a stray file must join the group without rewriting it (three_arg=%): %', three_arg, r;
    END IF;
  END LOOP;

  -- CONTROL: a longer form of the same number is this style, so it still updates the group
  -- once no other file has the code the group shows (#8411).
  UPDATE public.assets SET mg01_code = NULL, mg01_name = NULL WHERE id = own;
  INSERT INTO public.assets (id, filename, relative_path, file_type, quick_hash, modified_at, is_deleted, sku, mg01_code, mg01_name)
  VALUES (longer, 'e.png', 'contract/AAA8214AA/e.png', 'png', '8214-e', now(), false, 'aaa8214aaWB', 'C', 'variant');
  PERFORM public.rebuild_style_groups_batch(stray_last, 1);
  IF (SELECT mg01_code FROM public.style_groups WHERE id = g) IS DISTINCT FROM 'C' THEN
    RAISE EXCEPTION 'CONTRACT: a longer form of the style''s own number no longer updates its group';
  END IF;

  RAISE NOTICE 'OK: files named for another style join a group without supplying its details.';
END $test$;

ROLLBACK;
