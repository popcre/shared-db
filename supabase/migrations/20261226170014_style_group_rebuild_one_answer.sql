-- derived-from: 20261226164410
-- popcre/shared-db#8411. The nightly rebuild wrote each group once per batch that held one
-- of its files, with that batch's file details, so groups whose files disagree were
-- rewritten about 4.5 times a night and marked themselves changed for the next night.
--   1. A group's details now come from all of its live files. For Licensor and Property a
--      file that agrees with ColdLion comes first; then, and for every other detail, the
--      last file by id. Files named for another style are excluded as before.
--   2. The no-change guard ignores names and codes that the shared-name trigger owns.
--   3. The two-argument version calls the three-argument one, so both follow one rule.
-- Signatures, returned columns, settings and grants are unchanged.
-- Rollback: a forward migration restoring the two bodies of 20261226164410.

CREATE OR REPLACE FUNCTION public.rebuild_style_groups_batch(
  p_last_asset_id uuid,
  p_batch_size int,
  p_changed_since timestamptz
)
RETURNS TABLE(
  next_cursor uuid,
  groups_created int,
  assets_assigned int,
  assets_ungrouped int,
  done boolean,
  rows_examined int
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET statement_timeout = '120s'
SET lock_timeout = '0'
AS $$
DECLARE
  v_last_id uuid;
  v_groups_created int := 0;
  v_assets_assigned int := 0;
  v_ungrouped int := 0;
  v_done boolean;
  v_examined int := 0;
BEGIN
  IF p_batch_size IS NULL OR p_batch_size <= 0 THEN
    RAISE EXCEPTION 'a positive bounded batch size is required' USING ERRCODE = '22023';
  END IF;
  WITH changed_groups AS MATERIALIZED (
    SELECT id FROM public.style_groups
    WHERE p_changed_since IS NOT NULL AND style_group_changed_at > p_changed_since
  ), candidate_ids AS (
    -- The full arm uses the existing UUID primary key with an active filter.
    -- The changed-clock index filters changed rows; UUID ordering may sort that
    -- changed set. Changed-group cardinality is not capped by the output limit:
    -- mass edits can require many lateral probes and hit statement_timeout.
    -- The weekly full arm remains the convergence path after such a failed run.
    -- Each indexed arm contributes at most a batch; the global union deduplicates
    -- overlap before selecting the first batch in UUID order. No arm skips a
    -- candidate below the global cursor, even when membership overlaps clocks.
    SELECT id FROM (
      (SELECT a.id FROM public.assets a
       WHERE p_changed_since IS NULL AND a.is_deleted = false
         AND (p_last_asset_id IS NULL OR a.id > p_last_asset_id)
       ORDER BY a.id LIMIT p_batch_size)
      UNION
      (SELECT a.id FROM public.assets a
       WHERE p_changed_since IS NOT NULL AND a.is_deleted = false
         AND a.style_group_id IS NULL
         AND (p_last_asset_id IS NULL OR a.id > p_last_asset_id)
       ORDER BY a.id LIMIT p_batch_size)
      UNION
      (SELECT a.id FROM public.assets a
       WHERE p_changed_since IS NOT NULL AND a.is_deleted = false
         AND a.style_group_changed_at > p_changed_since
         AND (p_last_asset_id IS NULL OR a.id > p_last_asset_id)
       ORDER BY a.id LIMIT p_batch_size)
      UNION
      (SELECT member.id FROM changed_groups sg
       CROSS JOIN LATERAL (
         SELECT a.id FROM public.assets a
         WHERE a.style_group_id = sg.id AND a.is_deleted = false
           AND (p_last_asset_id IS NULL OR a.id > p_last_asset_id)
         ORDER BY a.id LIMIT p_batch_size
       ) member
       ORDER BY member.id LIMIT p_batch_size)
    ) candidates ORDER BY id LIMIT p_batch_size
  ),
  asset_batch AS (
    SELECT a.id, a.relative_path, a.filename, a.file_type, nullif(a.sku, '') AS file_sku,
           a.is_licensed, a.licensor_id, a.licensor_code, a.licensor_name,
           a.property_id, a.property_code, a.property_name,
           a.product_category, a.division_code, a.division_name,
           a.mg01_code, a.mg01_name, a.mg02_code, a.mg02_name,
           a.mg03_code, a.mg03_name, a.size_code, a.size_name
    FROM candidate_ids selected
    CROSS JOIN LATERAL (SELECT a.* FROM public.assets a WHERE a.id = selected.id LIMIT 1) a
  ),
  asset_skus AS (
    SELECT ab.*, k.sku,
      coalesce(NOT starts_with(upper(ab.file_sku), upper(k.sku))
           AND NOT starts_with(upper(k.sku), upper(ab.file_sku)), false) AS is_stray
    FROM asset_batch ab
    CROSS JOIN LATERAL (SELECT public.style_group_key_for_sku(ab.relative_path) AS sku) k
  ),
  batch_stats AS (
    SELECT count(*)::int AS total_fetched,
           (SELECT s.id FROM asset_skus s ORDER BY s.id DESC LIMIT 1) AS last_id
    FROM asset_skus
  ),
  grouped_assets AS (
    SELECT * FROM asset_skus WHERE sku IS NOT NULL
  ),
  -- Issue #2408 change 2: the complementary half of the batch. These are the assets
  -- whose path no longer yields a SKU; if one still carries a style group, that group
  -- is stale and is resolving the wrong licensor for it in the DAM libraries.
  ungroupable_assets AS (
    SELECT id FROM asset_skus WHERE sku IS NULL
  ),
  -- #8411: a group is judged from all of its live files, never from the batch alone.
  -- The batch's own files are added because they may not hold the group yet.
  group_file_ids AS (
    SELECT ga.sku, ga.id FROM grouped_assets ga
    UNION
    SELECT sg.sku, a.id
    FROM (SELECT DISTINCT sku FROM grouped_assets) t
    JOIN public.style_groups sg ON sg.sku = t.sku
    JOIN public.assets a ON a.style_group_id = sg.id AND a.is_deleted = false
    WHERE public.style_group_key_for_sku(a.relative_path) = sg.sku
  ),
  group_files AS (
    SELECT gf.sku, gf.id, a.relative_path,
           a.is_licensed, a.licensor_id, a.licensor_code, a.licensor_name,
           a.property_id, a.property_code, a.property_name,
           a.product_category, a.division_code, a.division_name,
           a.mg01_code, a.mg01_name, a.mg02_code, a.mg02_name,
           a.mg03_code, a.mg03_name, a.size_code, a.size_name,
      coalesce(NOT starts_with(upper(nullif(a.sku, '')), upper(gf.sku))
           AND NOT starts_with(upper(gf.sku), upper(nullif(a.sku, ''))), false) AS is_stray
    FROM group_file_ids gf
    JOIN public.assets a ON a.id = gf.id
  ),
  -- A stray file counts only for a new group that has no file of its own.
  deciding_files AS (
    SELECT gf.* FROM group_files gf
    WHERE NOT gf.is_stray
       OR (NOT EXISTS (SELECT 1 FROM public.style_groups sg WHERE sg.sku = gf.sku)
           AND NOT EXISTS (SELECT 1 FROM group_files own WHERE own.sku = gf.sku AND NOT own.is_stray))
  ),
  -- ColdLion decides item facts, so it is asked only where the files disagree.
  -- Items whose own Licensor and Property codes contradict each other are left out:
  -- either code can be the wrong one (u2giants/popdam3#2175).
  coldlion_answers AS MATERIALIZED (
    SELECT i.style_number, i.licensor_code, i.property_code
    FROM api.plm_item_list i
    WHERE i.style_number = ANY (ARRAY(
        SELECT df.sku FROM deciding_files df GROUP BY df.sku
        HAVING count(DISTINCT df.licensor_id) > 1 OR count(DISTINCT df.property_id) > 1))
      AND i.property_code IS NOT NULL
      AND (i.mg05_code IS NULL OR i.mg05_code = i.licensor_code)
  ),
  ranked_files AS (
    SELECT df.*, EXISTS (
        SELECT 1 FROM coldlion_answers ca
        JOIN core.property p ON p.code = ca.property_code AND p.id = df.property_id
        JOIN core.licensor l ON l.id = p.licensor_id AND l.code = ca.licensor_code
        WHERE ca.style_number = df.sku AND l.id = df.licensor_id
      ) AS agrees_with_coldlion
    FROM deciding_files df
  ),
  -- For each detail the first file in this order that has a value decides. The order
  -- never depends on the batch, so every batch and every night gives the same answer.
  sku_representatives AS (
    SELECT sku,
      (array_agg(relative_path ORDER BY id DESC))[1] AS relative_path,
      (array_agg(is_licensed ORDER BY agrees_with_coldlion DESC, id DESC) FILTER (WHERE is_licensed IS NOT NULL))[1] AS is_licensed,
      (array_agg(licensor_id ORDER BY agrees_with_coldlion DESC, id DESC) FILTER (WHERE licensor_id IS NOT NULL))[1] AS licensor_id,
      (array_agg(licensor_code ORDER BY agrees_with_coldlion DESC, id DESC) FILTER (WHERE licensor_code IS NOT NULL))[1] AS licensor_code,
      (array_agg(licensor_name ORDER BY agrees_with_coldlion DESC, id DESC) FILTER (WHERE licensor_name IS NOT NULL))[1] AS licensor_name,
      (array_agg(property_id ORDER BY agrees_with_coldlion DESC, id DESC) FILTER (WHERE property_id IS NOT NULL))[1] AS property_id,
      (array_agg(property_code ORDER BY agrees_with_coldlion DESC, id DESC) FILTER (WHERE property_code IS NOT NULL))[1] AS property_code,
      (array_agg(property_name ORDER BY agrees_with_coldlion DESC, id DESC) FILTER (WHERE property_name IS NOT NULL))[1] AS property_name,
      (array_agg(product_category ORDER BY id DESC) FILTER (WHERE product_category IS NOT NULL))[1] AS product_category,
      (array_agg(division_code ORDER BY id DESC) FILTER (WHERE division_code IS NOT NULL))[1] AS division_code,
      (array_agg(division_name ORDER BY id DESC) FILTER (WHERE division_name IS NOT NULL))[1] AS division_name,
      (array_agg(mg01_code ORDER BY id DESC) FILTER (WHERE mg01_code IS NOT NULL))[1] AS mg01_code,
      (array_agg(mg01_name ORDER BY id DESC) FILTER (WHERE mg01_name IS NOT NULL))[1] AS mg01_name,
      (array_agg(mg02_code ORDER BY id DESC) FILTER (WHERE mg02_code IS NOT NULL))[1] AS mg02_code,
      (array_agg(mg02_name ORDER BY id DESC) FILTER (WHERE mg02_name IS NOT NULL))[1] AS mg02_name,
      (array_agg(mg03_code ORDER BY id DESC) FILTER (WHERE mg03_code IS NOT NULL))[1] AS mg03_code,
      (array_agg(mg03_name ORDER BY id DESC) FILTER (WHERE mg03_name IS NOT NULL))[1] AS mg03_name,
      (array_agg(size_code ORDER BY id DESC) FILTER (WHERE size_code IS NOT NULL))[1] AS size_code,
      (array_agg(size_name ORDER BY id DESC) FILTER (WHERE size_name IS NOT NULL))[1] AS size_name
    FROM ranked_files
    GROUP BY sku
  ),
  sku_with_folder AS (
    SELECT sr.*,
      (
        SELECT string_agg(seg, '/' ORDER BY ord)
        FROM unnest(string_to_array(sr.relative_path, '/')) WITH ORDINALITY AS t(seg, ord)
        WHERE ord <= (
          SELECT min(t2.ord)
          FROM unnest(string_to_array(sr.relative_path, '/')) WITH ORDINALITY AS t2(seg, ord)
          WHERE t2.seg = sr.sku
        )
      ) AS folder_path
    FROM sku_representatives sr
  ),
  upserted_groups AS (
    INSERT INTO public.style_groups (
      sku, folder_path, is_licensed, licensor_id, licensor_code, licensor_name,
      property_id, property_code, property_name, product_category,
      division_code, division_name, mg01_code, mg01_name,
      mg02_code, mg02_name, mg03_code, mg03_name, size_code, size_name
    )
    SELECT
      sku, COALESCE(folder_path, sku), COALESCE(is_licensed, false), licensor_id, licensor_code, licensor_name,
      property_id, property_code, property_name, product_category,
      division_code, division_name, mg01_code, mg01_name,
      mg02_code, mg02_name, mg03_code, mg03_name, size_code, size_name
    FROM sku_with_folder
    ON CONFLICT (sku) DO UPDATE SET
      folder_path = COALESCE(EXCLUDED.folder_path, style_groups.folder_path),
      is_licensed = COALESCE(EXCLUDED.is_licensed, style_groups.is_licensed),
      licensor_id = COALESCE(EXCLUDED.licensor_id, style_groups.licensor_id),
      licensor_code = COALESCE(EXCLUDED.licensor_code, style_groups.licensor_code),
      licensor_name = COALESCE(EXCLUDED.licensor_name, style_groups.licensor_name),
      property_id = COALESCE(EXCLUDED.property_id, style_groups.property_id),
      property_code = COALESCE(EXCLUDED.property_code, style_groups.property_code),
      property_name = COALESCE(EXCLUDED.property_name, style_groups.property_name),
      product_category = COALESCE(EXCLUDED.product_category, style_groups.product_category),
      division_code = COALESCE(EXCLUDED.division_code, style_groups.division_code),
      division_name = COALESCE(EXCLUDED.division_name, style_groups.division_name),
      mg01_code = COALESCE(EXCLUDED.mg01_code, style_groups.mg01_code),
      mg01_name = COALESCE(EXCLUDED.mg01_name, style_groups.mg01_name),
      mg02_code = COALESCE(EXCLUDED.mg02_code, style_groups.mg02_code),
      mg02_name = COALESCE(EXCLUDED.mg02_name, style_groups.mg02_name),
      mg03_code = COALESCE(EXCLUDED.mg03_code, style_groups.mg03_code),
      mg03_name = COALESCE(EXCLUDED.mg03_name, style_groups.mg03_name),
      size_code = COALESCE(EXCLUDED.size_code, style_groups.size_code),
      size_name = COALESCE(EXCLUDED.size_name, style_groups.size_name),
      updated_at = now()
    -- Issue #2408 change 3: write the group only when the SET list would actually
    -- change one of its values. Derived mechanically from the SET list above, one
    -- clause per assigned column, in the same order. `updated_at` is intentionally
    -- absent - see the header.
    -- #8411: names and codes count only while no shared record is linked. With one,
    -- style_groups_derive_shared_names replaces them on save, so a file that spells
    -- the name differently would make the group look changed every time.
    WHERE (
         style_groups.folder_path      IS DISTINCT FROM COALESCE(EXCLUDED.folder_path, style_groups.folder_path)
      OR style_groups.is_licensed      IS DISTINCT FROM COALESCE(EXCLUDED.is_licensed, style_groups.is_licensed)
      OR style_groups.licensor_id      IS DISTINCT FROM COALESCE(EXCLUDED.licensor_id, style_groups.licensor_id)
      OR (COALESCE(EXCLUDED.licensor_id, style_groups.licensor_id) IS NULL AND (
               style_groups.licensor_code IS DISTINCT FROM COALESCE(EXCLUDED.licensor_code, style_groups.licensor_code)
            OR style_groups.licensor_name IS DISTINCT FROM COALESCE(EXCLUDED.licensor_name, style_groups.licensor_name)))
      OR style_groups.property_id      IS DISTINCT FROM COALESCE(EXCLUDED.property_id, style_groups.property_id)
      OR (COALESCE(EXCLUDED.property_id, style_groups.property_id) IS NULL AND (
               style_groups.property_code IS DISTINCT FROM COALESCE(EXCLUDED.property_code, style_groups.property_code)
            OR style_groups.property_name IS DISTINCT FROM COALESCE(EXCLUDED.property_name, style_groups.property_name)))
      OR style_groups.product_category IS DISTINCT FROM COALESCE(EXCLUDED.product_category, style_groups.product_category)
      OR style_groups.division_code    IS DISTINCT FROM COALESCE(EXCLUDED.division_code, style_groups.division_code)
      OR style_groups.division_name    IS DISTINCT FROM COALESCE(EXCLUDED.division_name, style_groups.division_name)
      OR style_groups.mg01_code        IS DISTINCT FROM COALESCE(EXCLUDED.mg01_code, style_groups.mg01_code)
      OR style_groups.mg01_name        IS DISTINCT FROM COALESCE(EXCLUDED.mg01_name, style_groups.mg01_name)
      OR style_groups.mg02_code        IS DISTINCT FROM COALESCE(EXCLUDED.mg02_code, style_groups.mg02_code)
      OR style_groups.mg02_name        IS DISTINCT FROM COALESCE(EXCLUDED.mg02_name, style_groups.mg02_name)
      OR style_groups.mg03_code        IS DISTINCT FROM COALESCE(EXCLUDED.mg03_code, style_groups.mg03_code)
      OR style_groups.mg03_name        IS DISTINCT FROM COALESCE(EXCLUDED.mg03_name, style_groups.mg03_name)
      OR style_groups.size_code        IS DISTINCT FROM COALESCE(EXCLUDED.size_code, style_groups.size_code)
      OR style_groups.size_name        IS DISTINCT FROM COALESCE(EXCLUDED.size_name, style_groups.size_name)
    )
    RETURNING id, sku
  ),
  -- Issue #2408: the assignment target set. `upserted_groups` alone is NO LONGER a
  -- complete list of this batch's groups, because the WHERE guard above suppresses the
  -- RETURNING row for every group that did not need writing. Reading style_groups alone
  -- is not complete either: this statement's own INSERTs are invisible to a sibling
  -- CTE's snapshot. The UNION of the two is complete and duplicate-free - see header.
  batch_groups AS (
    SELECT ug.id, ug.sku FROM upserted_groups ug
    UNION
    SELECT sg.id, sg.sku
    FROM public.style_groups sg
    JOIN grouped_assets ga ON ga.sku = sg.sku
  ),
  assigned AS (
    UPDATE public.assets a
    SET style_group_id = bg.id
    FROM grouped_assets ga
    JOIN batch_groups bg ON bg.sku = ga.sku
    WHERE a.id = ga.id
      -- Issue #2408 change 1: never re-stamp an asset that already holds this group.
      -- IS DISTINCT FROM, not `<>`: style_group_id is nullable and `<>` would return
      -- NULL for the NULL-to-value transition, silently skipping every new assignment.
      AND a.style_group_id IS DISTINCT FROM bg.id
    RETURNING 1
  ),
  -- Issue #2408 change 2: the ungroup arm. Disjoint from `assigned` by construction
  -- (sku IS NULL vs sku IS NOT NULL over the same asset_skus rows). The
  -- `style_group_id IS NOT NULL` guard keeps the ~37,593 legitimately ungrouped assets
  -- from being rewritten every night.
  ungrouped_assets AS (
    UPDATE public.assets a
    SET style_group_id = NULL
    FROM ungroupable_assets ua
    WHERE a.id = ua.id
      AND a.style_group_id IS NOT NULL
    RETURNING 1
  )
  SELECT
    (SELECT bs.last_id FROM batch_stats bs),
    (SELECT count(*)::int FROM upserted_groups),
    (SELECT count(*)::int FROM assigned),
    (SELECT count(*)::int FROM ungrouped_assets),
    (SELECT bs.total_fetched FROM batch_stats bs) < p_batch_size,
    (SELECT bs.total_fetched FROM batch_stats bs)
  INTO v_last_id, v_groups_created, v_assets_assigned, v_ungrouped, v_done, v_examined;

  -- rows_examined is selected candidate cardinality, summed across batches by
  -- the worker. It is not physical index/heap I/O; measure that with EXPLAIN.
  RETURN QUERY SELECT v_last_id, v_groups_created, v_assets_assigned, v_ungrouped, COALESCE(v_done, true), v_examined;
END;
$$;

CREATE OR REPLACE FUNCTION public.rebuild_style_groups_batch(
  p_last_asset_id uuid DEFAULT NULL,
  p_batch_size int DEFAULT 500
)
RETURNS TABLE(
  next_cursor uuid,
  groups_created int,
  assets_assigned int,
  assets_ungrouped int,
  done boolean
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
SET statement_timeout = '120s'
SET lock_timeout = '0'
AS $$
BEGIN
  -- A full walk: no lower bound for changes.
  RETURN QUERY
  SELECT r.next_cursor, r.groups_created, r.assets_assigned, r.assets_ungrouped, r.done
  FROM public.rebuild_style_groups_batch(p_last_asset_id, p_batch_size, NULL::timestamptz) r;
END;
$$;
