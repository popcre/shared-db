-- popcre/shared-db#8411. Synthetic rows only; every change rolls back.
BEGIN;

CREATE FUNCTION pg_temp.walk(p_from uuid, p_size int, p_since timestamptz) RETURNS int
LANGUAGE plpgsql AS $walk$
DECLARE c uuid := p_from; w int := 0; r record;
BEGIN
  LOOP
    SELECT * INTO r FROM public.rebuild_style_groups_batch(c, p_size, p_since);
    w := w + r.groups_created;
    EXIT WHEN r.done;
    c := r.next_cursor;
  END LOOP;
  RETURN w;
END $walk$;

DO $test$
DECLARE
  base_cursor uuid := 'ffffffff-ffff-4fff-8fff-ffffffffffa0';
  f1 uuid := 'ffffffff-ffff-4fff-8fff-ffffffffffa1';
  f2 uuid := 'ffffffff-ffff-4fff-8fff-ffffffffffa2';
  f3 uuid := 'ffffffff-ffff-4fff-8fff-ffffffffffa3';
  stray uuid := 'ffffffff-ffff-4fff-8fff-ffffffffffa5';
  lic uuid;
  prop_right uuid;
  prop_other uuid;
  prop_name text;
  item text := 'BBB8411BB';
  g uuid;
  ig uuid;
  size int;
  writes int;
  answer jsonb;
  first_answer jsonb;
  cutoff timestamptz;
  old_clock timestamptz;
BEGIN
  IF EXISTS (SELECT 1 FROM public.assets WHERE NOT is_deleted AND id > base_cursor) THEN
    RAISE EXCEPTION 'SETUP: existing rows overlap one-answer fixture UUID range';
  END IF;

  -- Three files of one group that disagree, plus a file named for another style.
  INSERT INTO public.assets (id, filename, relative_path, file_type, quick_hash, modified_at, is_deleted, sku, mg01_code, size_code)
  VALUES
    (f1, '1.png', 'contract/AAA8411AA/1.png', 'png', '8411-1', now(), false, 'AAA8411AA', 'A', 'S1'),
    (f2, '2.png', 'contract/AAA8411AA/2.png', 'png', '8411-2', now(), false, 'AAA8411AA', 'B', 'S2'),
    (f3, '3.png', 'contract/AAA8411AA/3.png', 'png', '8411-3', now(), false, 'AAA8411AA', 'C', NULL),
    (stray, '5.png', 'contract/AAA8411AA/5.png', 'png', '8411-5', now(), false, 'ZZZ8411ZZ', 'Z', 'SZ');
  PERFORM pg_temp.walk(base_cursor, 100, NULL);
  SELECT style_group_id INTO g FROM public.assets WHERE id = f1;
  IF g IS NULL OR EXISTS (SELECT 1 FROM public.assets WHERE id IN (f1, f2, f3, stray) AND style_group_id IS DISTINCT FROM g) THEN
    RAISE EXCEPTION 'CONTRACT: the files of one folder are not in one group';
  END IF;

  -- Same answer at every batch size, at most one write in a run, none in the next.
  FOREACH size IN ARRAY ARRAY[1, 2, 3, 200, 500] LOOP
    UPDATE public.style_groups SET mg01_code = 'stale', size_code = 'stale' WHERE id = g;
    writes := pg_temp.walk(base_cursor, size, NULL);
    SELECT to_jsonb(s) - 'updated_at' - 'style_group_changed_at' INTO answer FROM public.style_groups s WHERE id = g;
    first_answer := coalesce(first_answer, answer);
    IF answer IS DISTINCT FROM first_answer THEN
      RAISE EXCEPTION 'CONTRACT: batch size % gives a different answer', size;
    END IF;
    IF answer ->> 'mg01_code' IS DISTINCT FROM 'C' OR answer ->> 'size_code' IS DISTINCT FROM 'S2' THEN
      RAISE EXCEPTION 'CONTRACT: the last own file with a value must decide, got % / %', answer ->> 'mg01_code', answer ->> 'size_code';
    END IF;
    IF writes <> 1 THEN
      RAISE EXCEPTION 'CONTRACT: batch size % wrote the group % times in one run', size, writes;
    END IF;
    SELECT style_group_changed_at INTO old_clock FROM public.style_groups WHERE id = g;
    -- Run first, read after: one statement would not see what the run wrote.
    writes := pg_temp.walk(base_cursor, size, NULL);
    IF writes <> 0
       OR (SELECT style_group_changed_at FROM public.style_groups WHERE id = g) IS DISTINCT FROM old_clock THEN
      RAISE EXCEPTION 'CONTRACT: batch size % wrote an unchanged group in the next run', size;
    END IF;
  END LOOP;

  -- The version without a change date follows the same rule.
  SELECT groups_created INTO writes FROM public.rebuild_style_groups_batch(base_cursor, 1);
  IF writes <> 0 THEN
    RAISE EXCEPTION 'CONTRACT: the two-argument version still writes the first batch''s own answer';
  END IF;

  -- A real change to a file reaches its group in a changes-only run.
  cutoff := clock_timestamp();
  UPDATE public.assets SET mg01_code = 'D' WHERE id = f3;
  writes := pg_temp.walk(base_cursor, 1, cutoff);
  IF writes <> 1
     OR (SELECT mg01_code FROM public.style_groups WHERE id = g) IS DISTINCT FROM 'D' THEN
    RAISE EXCEPTION 'CONTRACT: a real change to a file did not reach its group';
  END IF;

  -- A file spelling a linked Property's name its own way does not rewrite the group.
  prop_name := 'ZZ8411 Property';
  INSERT INTO plm.licensing_write_authorization
    (backend_pid, transaction_id, target_table, write_kind, plan_id, plan_hash, actor, protected_columns, expires_at)
  VALUES
    (pg_backend_pid(), txid_current(), 'core.licensor', 'scrape_consolidation', gen_random_uuid(), repeat('1', 64),
     'issue-8411-contract-test', ARRAY['name', 'code', 'status'], clock_timestamp() + interval '1 minute'),
    (pg_backend_pid(), txid_current(), 'core.property', 'licensing_review_create', gen_random_uuid(), repeat('2', 64),
     'issue-8411-contract-test', ARRAY['licensor_id', 'name', 'code', 'status'], clock_timestamp() + interval '1 minute'),
    (pg_backend_pid(), txid_current(), 'core.property', 'licensing_review_create', gen_random_uuid(), repeat('3', 64),
     'issue-8411-contract-test', ARRAY['licensor_id', 'name', 'code', 'status'], clock_timestamp() + interval '1 minute');
  INSERT INTO core.licensor (name, code, status) VALUES ('ZZ8411 Licensor', 'ZZ8411L', 'active') RETURNING id INTO lic;
  INSERT INTO core.property (licensor_id, name, code, status)
  VALUES (lic, prop_name, 'ZZ8411P', 'potential') RETURNING id INTO prop_right;
  INSERT INTO core.property (licensor_id, name, code, status)
  VALUES (lic, 'ZZ8411 Other', 'ZZ8411O', 'potential') RETURNING id INTO prop_other;
  UPDATE public.assets SET licensor_id = lic, licensor_name = 'other spelling', property_id = prop_right,
    property_name = 'other spelling' WHERE id IN (f1, f2, f3);
  PERFORM pg_temp.walk(base_cursor, 100, NULL);
  IF (SELECT property_name FROM public.style_groups WHERE id = g) IS DISTINCT FROM prop_name THEN
    RAISE EXCEPTION 'CONTRACT: the group does not show the shared Property name';
  END IF;
  IF pg_temp.walk(base_cursor, 100, NULL) <> 0 THEN
    RAISE EXCEPTION 'CONTRACT: a name that the shared record owns still rewrites the group';
  END IF;

  -- Where files disagree on Property, the file that agrees with ColdLion decides.
  INSERT INTO plm.item (item_number, style_number, description, licensor_id, property_id, source_system, source_id, raw)
  VALUES (item, item, 'contract item', lic, prop_right, 'coldlion', 'ZZCO|ZZ001|' || item,
          jsonb_build_object('companyCode', 'ZZCO', 'divisionCode', 'ZZ001', 'itemNo', item, 'merchGroup05', 'ZZ8411L'));
  IF NOT EXISTS (SELECT 1 FROM api.plm_item_list WHERE style_number = item AND licensor_code = 'ZZ8411L' AND property_code = 'ZZ8411P') THEN
    RAISE EXCEPTION 'SETUP: the ColdLion item list does not show the contract item';
  END IF;
  UPDATE public.assets SET sku = item, relative_path = 'contract/' || item || '/' || filename, style_group_id = NULL,
    licensor_id = lic, property_id = CASE WHEN id = f1 THEN prop_right ELSE prop_other END WHERE id IN (f1, f2, f3);
  PERFORM pg_temp.walk(base_cursor, 100, NULL);
  SELECT style_group_id INTO ig FROM public.assets WHERE id = f1;
  IF ig IS NOT DISTINCT FROM g OR (SELECT property_id FROM public.style_groups WHERE id = ig) IS DISTINCT FROM prop_right THEN
    RAISE EXCEPTION 'CONTRACT: the file that agrees with ColdLion did not decide the Property';
  END IF;
  IF pg_temp.walk(base_cursor, 1, NULL) <> 0 THEN
    RAISE EXCEPTION 'CONTRACT: the ColdLion answer changes from batch to batch';
  END IF;

  RAISE NOTICE 'OK: one answer per group, whatever the batch.';
END $test$;

ROLLBACK;
