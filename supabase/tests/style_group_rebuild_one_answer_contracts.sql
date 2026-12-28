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
  v_item text := 'BBB8411BB';
  g uuid;
  ig uuid;
  size int;
  writes int;
  answer jsonb;
  first_answer jsonb;
  cutoff timestamptz;
  old_clock timestamptz;
  cap uuid;
  retired_item uuid;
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
    IF answer ->> 'mg01_code' IS DISTINCT FROM 'A' OR answer ->> 'size_code' IS DISTINCT FROM 'S1' THEN
      RAISE EXCEPTION 'CONTRACT: the first own file with a value must decide, got % / %', answer ->> 'mg01_code', answer ->> 'size_code';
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
  UPDATE public.assets SET mg01_code = 'D' WHERE id = f1;
  writes := pg_temp.walk(base_cursor, 1, cutoff);
  IF writes <> 1
     OR (SELECT mg01_code FROM public.style_groups WHERE id = g) IS DISTINCT FROM 'D' THEN
    RAISE EXCEPTION 'CONTRACT: a code no file has any more stayed on the group';
  END IF;
  cutoff := clock_timestamp();
  UPDATE public.assets SET mg01_code = 'E', mg01_name = 'Name E' WHERE id IN (f1, f2, f3);
  writes := pg_temp.walk(base_cursor, 1, cutoff);
  IF writes <> 1 OR (SELECT mg01_code || mg01_name FROM public.style_groups WHERE id = g) IS DISTINCT FROM 'EName E' THEN
    RAISE EXCEPTION 'CONTRACT: a real change to a file did not reach its group';
  END IF;

  -- What the group shows now stays while a file has it, and a code brings its own name.
  UPDATE public.assets SET mg01_code = 'F', mg01_name = 'Name F' WHERE id IN (f1, f3);
  writes := pg_temp.walk(base_cursor, 2, NULL);
  IF writes <> 0 OR (SELECT mg01_code || mg01_name FROM public.style_groups WHERE id = g) IS DISTINCT FROM 'EName E' THEN
    RAISE EXCEPTION 'CONTRACT: the group lost a code that one of its files still has';
  END IF;

  -- A name is not replaced by a bare code or by nothing, whatever the batch; a file's
  -- real name for the same code still arrives, and wins over a bare code.
  FOREACH size IN ARRAY ARRAY[1, 2, 500] LOOP
    FOREACH prop_name IN ARRAY ARRAY['E', 'x', NULL] LOOP
      UPDATE public.assets SET mg01_code = 'E', mg01_name = prop_name WHERE id IN (f1, f2, f3);
      writes := pg_temp.walk(base_cursor, size, NULL);
      IF writes <> 0 OR (SELECT mg01_code || mg01_name FROM public.style_groups WHERE id = g) IS DISTINCT FROM 'EName E' THEN
        RAISE EXCEPTION 'CONTRACT: batch size % replaced a name by a bare code or nothing (%)', size, prop_name;
      END IF;
    END LOOP;
    UPDATE public.assets SET mg01_name = CASE WHEN id = f3 THEN 'Better E' ELSE 'E' END WHERE id IN (f1, f2, f3);
    writes := pg_temp.walk(base_cursor, size, NULL);
    IF writes <> 1 OR (SELECT mg01_code || mg01_name FROM public.style_groups WHERE id = g) IS DISTINCT FROM 'EBetter E' THEN
      RAISE EXCEPTION 'CONTRACT: batch size % kept a real name from its group', size;
    END IF;
    UPDATE public.style_groups SET mg01_name = 'Name E' WHERE id = g;
  END LOOP;
  UPDATE public.assets SET mg01_name = 'Name E' WHERE id = f2;
  UPDATE public.assets SET mg01_code = 'F', mg01_name = 'Name F' WHERE id IN (f1, f3);

  -- A new group gets the same codes however its files are split over batches.
  FOREACH size IN ARRAY ARRAY[1, 2, 500] LOOP
    UPDATE public.assets SET style_group_id = NULL WHERE id IN (f1, f2, f3, stray);
    DELETE FROM public.style_groups WHERE id = g;
    PERFORM pg_temp.walk(base_cursor, size, NULL);
    SELECT style_group_id INTO g FROM public.assets WHERE id = f1;
    IF (SELECT mg01_code || mg01_name FROM public.style_groups WHERE id = g) IS DISTINCT FROM 'FName F' THEN
      RAISE EXCEPTION 'CONTRACT: batch size % gives a new group another answer', size;
    END IF;
  END LOOP;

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
  VALUES (v_item, v_item, 'contract item', lic, prop_right, 'coldlion', 'ZZCO|ZZ001|' || v_item,
          jsonb_build_object('companyCode', 'ZZCO', 'divisionCode', 'ZZ001', 'itemNo', v_item, 'merchGroup05', 'ZZ8411L'));
  IF NOT EXISTS (SELECT 1 FROM api.plm_item_list WHERE style_number = v_item AND licensor_code = 'ZZ8411L' AND property_code = 'ZZ8411P') THEN
    RAISE EXCEPTION 'SETUP: the ColdLion item list does not show the contract item';
  END IF;
  UPDATE public.assets SET sku = v_item, relative_path = 'contract/' || v_item || '/' || filename, style_group_id = NULL,
    licensor_id = lic, property_id = CASE WHEN id = f1 THEN prop_right ELSE prop_other END WHERE id IN (f1, f2, f3);
  PERFORM pg_temp.walk(base_cursor, 100, NULL);
  SELECT style_group_id INTO ig FROM public.assets WHERE id = f1;
  IF ig IS NOT DISTINCT FROM g OR (SELECT property_id FROM public.style_groups WHERE id = ig) IS DISTINCT FROM prop_right THEN
    RAISE EXCEPTION 'CONTRACT: the file that agrees with ColdLion did not decide the Property';
  END IF;
  IF pg_temp.walk(base_cursor, 1, NULL) <> 0 THEN
    RAISE EXCEPTION 'CONTRACT: the ColdLion answer changes from batch to batch';
  END IF;

  -- The retired copy points to a different Property and division. Only the current
  -- copy can decide, even when a file and the group still agree with the retired copy.
  INSERT INTO plm.item (item_number, style_number, description, licensor_id, property_id, source_system, source_id, raw)
  VALUES (v_item, v_item, 'contract retired item', lic, prop_other, 'coldlion', 'ZZCO|EP001|' || v_item,
          jsonb_build_object('companyCode', 'ZZCO', 'divisionCode', 'EP001', 'itemNo', v_item, 'merchGroup05', 'ZZ8411L'))
  RETURNING id INTO retired_item;
  IF (SELECT count(*) FROM api.plm_item_list WHERE style_number = v_item AND is_current) <> 1
     OR (SELECT count(*) FROM api.plm_item_list WHERE style_number = v_item AND NOT is_current) <> 1 THEN
    RAISE EXCEPTION 'SETUP: expected one current and one non-current item';
  END IF;
  UPDATE public.assets SET division_code = CASE WHEN id = f1 THEN 'ZZ001' ELSE 'EP001' END
  WHERE id IN (f1, f2, f3);
  UPDATE public.style_groups SET division_code = 'EP001', property_id = prop_other WHERE id = ig;
  writes := pg_temp.walk(base_cursor, 1, NULL);
  IF writes <> 1 OR NOT EXISTS (
    SELECT 1 FROM public.style_groups WHERE id = ig AND division_code = 'ZZ001' AND property_id = prop_right
  ) THEN
    RAISE EXCEPTION 'CONTRACT: the retired copy prevented the current item from deciding';
  END IF;
  IF pg_temp.walk(base_cursor, 1, NULL) <> 0 THEN
    RAISE EXCEPTION 'CONTRACT: the next rebuild must write zero rows';
  END IF;

  -- With only the retired copy eligible for lookup, the agreeing group and its files
  -- keep their existing values. Re-enable the current copy for subsequent cases.
  UPDATE plm.item SET status = 'inactive' WHERE item_number = v_item AND id <> retired_item;
  DELETE FROM plm.item WHERE id = retired_item;
  IF (SELECT count(*) FROM api.plm_item_list WHERE style_number = v_item AND NOT is_current) <> 1 THEN
    RAISE EXCEPTION 'SETUP: expected a non-current item only';
  END IF;
  UPDATE public.style_groups SET division_code = 'EP001', property_id = prop_other WHERE id = ig;
  SELECT to_jsonb(s) INTO answer FROM public.style_groups s WHERE id = ig;
  writes := pg_temp.walk(base_cursor, 1, NULL);
  IF writes <> 0 OR (SELECT to_jsonb(s) FROM public.style_groups s WHERE id = ig) IS DISTINCT FROM answer THEN
    RAISE EXCEPTION 'CONTRACT: a non-current-only item changed the group';
  END IF;
  UPDATE plm.item SET status = 'active' WHERE item_number = v_item;

  -- The licensor's submission outranks ColdLion: when the latest ones all name another
  -- Property that has a code, ColdLion does not decide and the last file does.
  INSERT INTO plm.licensor_submission_pdf_capture
    (capture_key, source_root, year_from, year_to, reader, expected_file_count, status, completed_at)
  VALUES ('issue-8411-contract', 'contract', 2024, 2026, 'contract', 4, 'complete', now()) RETURNING id INTO cap;
  INSERT INTO plm.licensor_submission_pdf
    (capture_id, nas_path, file_size_bytes, licensor_folder, submission_year, style_code, portal_system, properties, text_length)
  VALUES (cap, 'old.pdf', 1, 'contract', 2024, v_item, 'contract', ARRAY[prop_name], 1),
         (cap, 'new.pdf', 1, 'contract', 2026, v_item, 'contract', ARRAY['zz8411 other'], 1);
  FOREACH size IN ARRAY ARRAY[1, 500] LOOP
    UPDATE public.style_groups SET property_id = prop_right WHERE id = ig;
    PERFORM pg_temp.walk(base_cursor, size, NULL);
    IF (SELECT property_id FROM public.style_groups WHERE id = ig) IS DISTINCT FROM prop_other THEN
      RAISE EXCEPTION 'CONTRACT: ColdLion overruled the latest submission';
    END IF;
  END LOOP;
  -- ColdLion decides again when the latest submissions disagree, name a Property nobody
  -- has approved, or come from a load that is not complete.
  FOREACH answer IN ARRAY ARRAY['["ZZ8411 Property"]', '["ZZ8411 Unknown"]', '["ZZ8411 Other", "ZZ8411 Property"]']::jsonb[] LOOP
    INSERT INTO plm.licensor_submission_pdf
      (capture_id, nas_path, file_size_bytes, licensor_folder, submission_year, style_code, portal_system, properties, text_length)
    VALUES (cap, 'second.pdf', 1, 'contract', 2026, v_item, 'contract',
            ARRAY(SELECT jsonb_array_elements_text(answer)), 1);
    PERFORM pg_temp.walk(base_cursor, 100, NULL);
    IF (SELECT property_id FROM public.style_groups WHERE id = ig) IS DISTINCT FROM prop_right THEN
      RAISE EXCEPTION 'CONTRACT: unclear submissions (%) overruled ColdLion', answer;
    END IF;
    DELETE FROM plm.licensor_submission_pdf WHERE capture_id = cap AND nas_path = 'second.pdf';
    PERFORM pg_temp.walk(base_cursor, 100, NULL);
  END LOOP;
  UPDATE plm.licensor_submission_pdf_capture SET status = 'loading', completed_at = NULL WHERE id = cap;
  PERFORM pg_temp.walk(base_cursor, 100, NULL);
  IF (SELECT property_id FROM public.style_groups WHERE id = ig) IS DISTINCT FROM prop_right THEN
    RAISE EXCEPTION 'CONTRACT: an incomplete load overruled ColdLion';
  END IF;

  -- The leave-alone list: ColdLion does not decide the listed parts, and still decides the other.
  INSERT INTO public.admin_config (key, value)
  VALUES ('FILES_FOLLOW_COLDLION', jsonb_build_object('leave_alone', jsonb_build_object(v_item, '{"division": "contract", "licensing": "contract"}'::jsonb)))
  ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value;
  UPDATE public.assets SET division_code = CASE WHEN id = f2 THEN 'ZZ001' ELSE 'ZZ009' END WHERE id IN (f1, f2, f3);
  UPDATE public.style_groups SET division_code = 'ZZ009' WHERE id = ig;
  PERFORM pg_temp.walk(base_cursor, 100, NULL);
  IF (SELECT property_id FROM public.style_groups WHERE id = ig) IS DISTINCT FROM prop_other
     OR (SELECT division_code FROM public.style_groups WHERE id = ig) IS DISTINCT FROM 'ZZ009' THEN
    RAISE EXCEPTION 'CONTRACT: ColdLion decided an item on the leave-alone list';
  END IF;
  UPDATE public.admin_config SET value = jsonb_build_object('leave_alone', jsonb_build_object(v_item, '{"division": "contract"}'::jsonb))
  WHERE key = 'FILES_FOLLOW_COLDLION';
  PERFORM pg_temp.walk(base_cursor, 100, NULL);
  IF (SELECT property_id FROM public.style_groups WHERE id = ig) IS DISTINCT FROM prop_right
     OR (SELECT division_code FROM public.style_groups WHERE id = ig) IS DISTINCT FROM 'ZZ009' THEN
    RAISE EXCEPTION 'CONTRACT: a listed division also held the licensing';
  END IF;
  UPDATE public.admin_config SET value = jsonb_build_object('leave_alone', jsonb_build_object(v_item, '{"licensing": "contract"}'::jsonb))
  WHERE key = 'FILES_FOLLOW_COLDLION';
  PERFORM pg_temp.walk(base_cursor, 100, NULL);
  IF (SELECT property_id FROM public.style_groups WHERE id = ig) IS DISTINCT FROM prop_other
     OR (SELECT division_code FROM public.style_groups WHERE id = ig) IS DISTINCT FROM 'ZZ001' THEN
    RAISE EXCEPTION 'CONTRACT: a listed licensing also held the division';
  END IF;
  DELETE FROM public.admin_config WHERE key = 'FILES_FOLLOW_COLDLION';
  PERFORM pg_temp.walk(base_cursor, 100, NULL);
  IF (SELECT property_id FROM public.style_groups WHERE id = ig) IS DISTINCT FROM prop_right
     OR (SELECT division_code FROM public.style_groups WHERE id = ig) IS DISTINCT FROM 'ZZ001' THEN
    RAISE EXCEPTION 'CONTRACT: an item off the leave-alone list does not follow ColdLion';
  END IF;

  -- Division, both directions: ColdLion's is taken when one file has it, and kept
  -- when the others disagree. The first and the last file are the wrong ones.
  FOREACH size IN ARRAY ARRAY[1, 2, 3, 500] LOOP
    FOREACH prop_name IN ARRAY ARRAY['ZZ001', 'ZZ002'] LOOP
      UPDATE plm.item SET raw = raw || jsonb_build_object('divisionCode', prop_name) WHERE item_number = v_item;
      UPDATE public.assets SET division_code = CASE WHEN id = f2 THEN prop_name ELSE 'ZZ009' END,
        division_name = CASE WHEN id = f2 THEN 'Name ' || prop_name ELSE 'Name ZZ009' END WHERE id IN (f1, f2, f3);
      UPDATE public.style_groups SET division_code = 'ZZ009', division_name = 'Name ZZ009' WHERE id = ig;
      writes := pg_temp.walk(base_cursor, size, NULL);
      IF writes <> 1 OR (SELECT division_code || division_name FROM public.style_groups WHERE id = ig)
           IS DISTINCT FROM prop_name || 'Name ' || prop_name THEN
        RAISE EXCEPTION 'CONTRACT: batch size % did not correct the division to ColdLion''s % (% writes)', size, prop_name, writes;
      END IF;
      writes := pg_temp.walk(base_cursor, size, NULL);
      IF writes <> 0 THEN
        RAISE EXCEPTION 'CONTRACT: batch size % moved a group away from ColdLion''s division', size;
      END IF;
      -- No file has ColdLion's division: the group keeps it, and none is invented.
      UPDATE public.assets SET division_code = 'ZZ009', division_name = 'Name ZZ009' WHERE id = f2;
      writes := pg_temp.walk(base_cursor, size, NULL);
      IF writes <> 0 THEN
        RAISE EXCEPTION 'CONTRACT: a division ColdLion confirms was replaced by a file''s';
      END IF;
    END LOOP;
  END LOOP;
  UPDATE public.style_groups SET division_code = NULL, division_name = NULL WHERE id = ig;
  PERFORM pg_temp.walk(base_cursor, 2, NULL);
  IF (SELECT division_code FROM public.style_groups WHERE id = ig) IS DISTINCT FROM 'ZZ009' THEN
    RAISE EXCEPTION 'CONTRACT: a division was invented that no file has';
  END IF;

  -- ColdLion's merchandise group codes were rebuilt: they never replace the group's,
  -- not even when a file has them.
  UPDATE plm.item SET raw = raw || '{"merchGroup01": "N1", "merchGroup02": "N2", "merchGroup03": "N3"}'::jsonb
  WHERE item_number = v_item;
  IF NOT EXISTS (SELECT 1 FROM api.plm_item_list
                 WHERE style_number = v_item AND mg01_code = 'N1' AND mg02_code = 'N2' AND mg03_code = 'N3') THEN
    RAISE EXCEPTION 'SETUP: the ColdLion item list does not show the merchandise groups';
  END IF;
  UPDATE public.assets SET
    mg01_code = CASE WHEN id = f1 THEN 'O1' ELSE 'N1' END, mg01_name = CASE WHEN id = f1 THEN 'Old one' ELSE 'New one' END,
    mg02_code = CASE WHEN id = f1 THEN 'O2' ELSE 'N2' END, mg02_name = CASE WHEN id = f1 THEN 'Old two' ELSE 'New two' END,
    mg03_code = CASE WHEN id = f1 THEN 'O3' ELSE 'N3' END, mg03_name = CASE WHEN id = f1 THEN 'Old three' ELSE 'New three' END
  WHERE id IN (f1, f2, f3);
  UPDATE public.style_groups SET mg01_code = 'O1', mg01_name = 'Old one', mg02_code = 'O2', mg02_name = 'Old two',
    mg03_code = 'O3', mg03_name = 'Old three' WHERE id = ig;
  FOREACH size IN ARRAY ARRAY[1, 2, 3, 200, 500] LOOP
    writes := pg_temp.walk(base_cursor, size, NULL);
    IF writes <> 0 THEN
      RAISE EXCEPTION 'CONTRACT: batch size % replaced a merchandise group by ColdLion''s', size;
    END IF;
  END LOOP;

  -- ColdLion's size code is a placeholder and never replaces a real size.
  UPDATE plm.item SET raw = raw || '{"sizeRangeCode": "NS"}'::jsonb WHERE item_number = v_item;
  UPDATE public.assets SET size_code = 'NS' WHERE id = f2;
  PERFORM pg_temp.walk(base_cursor, 1, NULL);
  IF (SELECT size_code FROM public.style_groups WHERE id = ig) IS DISTINCT FROM 'S1' THEN
    RAISE EXCEPTION 'CONTRACT: the placeholder size replaced a real one';
  END IF;

  RAISE NOTICE 'OK: one answer per group, whatever the batch.';
END $test$;

ROLLBACK;
