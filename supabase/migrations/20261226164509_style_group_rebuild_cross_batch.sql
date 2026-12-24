-- derived-from: 20261226164410, 20261012012727
-- #8223: SKU edits affect representative selection, so advance the asset clock.
-- Both rebuilds look beyond the batch only for a new group with no local match.
-- Rollback: restore the three previous function bodies in a forward migration.

CREATE OR REPLACE FUNCTION public.stamp_style_group_asset_change()
RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = public, pg_temp AS $clock$
BEGIN
  IF TG_OP = 'INSERT' OR ROW(NEW.sku, NEW.relative_path, NEW.filename, NEW.file_type, NEW.is_licensed, NEW.licensor_id, NEW.licensor_code, NEW.licensor_name, NEW.property_id, NEW.property_code, NEW.property_name, NEW.product_category, NEW.division_code, NEW.division_name, NEW.mg01_code, NEW.mg01_name, NEW.mg02_code, NEW.mg02_name, NEW.mg03_code, NEW.mg03_name, NEW.size_code, NEW.size_name, NEW.style_group_id, NEW.is_deleted) IS DISTINCT FROM ROW(OLD.sku, OLD.relative_path, OLD.filename, OLD.file_type, OLD.is_licensed, OLD.licensor_id, OLD.licensor_code, OLD.licensor_name, OLD.property_id, OLD.property_code, OLD.property_name, OLD.product_category, OLD.division_code, OLD.division_name, OLD.mg01_code, OLD.mg01_name, OLD.mg02_code, OLD.mg02_name, OLD.mg03_code, OLD.mg03_name, OLD.size_code, OLD.size_name, OLD.style_group_id, OLD.is_deleted) THEN
    PERFORM pg_advisory_xact_lock_shared(hashtext('style-group-change-clock-2421'));
    NEW.style_group_changed_at := clock_timestamp();
  ELSE
    -- Never let a caller silently replace the processing clock.
    NEW.style_group_changed_at := OLD.style_group_changed_at;
  END IF;
  RETURN NEW;
END;
$clock$;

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
DECLARE
  v_last_id uuid;
  v_groups_created int := 0;
  v_assets_assigned int := 0;
  v_ungrouped int := 0;
  v_done boolean;
BEGIN
  WITH asset_batch AS (
    SELECT a.id, a.relative_path, nullif(a.sku, '') AS file_sku
    FROM public.assets a
    WHERE a.is_deleted = false
      AND (p_last_asset_id IS NULL OR a.id > p_last_asset_id)
    ORDER BY a.id
    LIMIT p_batch_size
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
  batch_representatives AS (
    SELECT DISTINCT ON (sku) sku, id, is_stray
    FROM grouped_assets ga
    WHERE NOT ga.is_stray
       OR NOT EXISTS (SELECT 1 FROM public.style_groups sg WHERE sg.sku = ga.sku)
    ORDER BY sku, is_stray, id
  ),
  sku_representatives AS (
    SELECT br.sku,
      a.relative_path, a.is_licensed, a.licensor_id, a.licensor_code, a.licensor_name,
      a.property_id, a.property_code, a.property_name, a.product_category,
      a.division_code, a.division_name, a.mg01_code, a.mg01_name,
      a.mg02_code, a.mg02_name, a.mg03_code, a.mg03_name, a.size_code, a.size_name
    FROM batch_representatives br
    -- Keep the stray fallback only if the whole style lacks a matching file.
    -- The path filter supports the trigram index; the key decides membership.
    JOIN public.assets a ON a.id = COALESCE(CASE WHEN br.is_stray THEN (
      SELECT other.id FROM public.assets other
      WHERE other.is_deleted = false
        AND other.relative_path LIKE '%' || br.sku || '/%'
        AND public.style_group_key_for_sku(other.relative_path) = br.sku
        AND (nullif(other.sku, '') IS NULL
          OR starts_with(upper(other.sku), upper(br.sku))
          OR starts_with(upper(br.sku), upper(other.sku)))
      ORDER BY other.id LIMIT 1
    ) END, br.id)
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
    WHERE (
         style_groups.folder_path      IS DISTINCT FROM COALESCE(EXCLUDED.folder_path, style_groups.folder_path)
      OR style_groups.is_licensed      IS DISTINCT FROM COALESCE(EXCLUDED.is_licensed, style_groups.is_licensed)
      OR style_groups.licensor_id      IS DISTINCT FROM COALESCE(EXCLUDED.licensor_id, style_groups.licensor_id)
      OR style_groups.licensor_code    IS DISTINCT FROM COALESCE(EXCLUDED.licensor_code, style_groups.licensor_code)
      OR style_groups.licensor_name    IS DISTINCT FROM COALESCE(EXCLUDED.licensor_name, style_groups.licensor_name)
      OR style_groups.property_id      IS DISTINCT FROM COALESCE(EXCLUDED.property_id, style_groups.property_id)
      OR style_groups.property_code    IS DISTINCT FROM COALESCE(EXCLUDED.property_code, style_groups.property_code)
      OR style_groups.property_name    IS DISTINCT FROM COALESCE(EXCLUDED.property_name, style_groups.property_name)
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
    (SELECT bs.total_fetched FROM batch_stats bs) < p_batch_size
  INTO v_last_id, v_groups_created, v_assets_assigned, v_ungrouped, v_done;

  RETURN QUERY SELECT v_last_id, v_groups_created, v_assets_assigned, v_ungrouped, COALESCE(v_done, true);
END;
$$;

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
    SELECT a.id, a.relative_path, nullif(a.sku, '') AS file_sku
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
  batch_representatives AS (
    SELECT DISTINCT ON (sku) sku, id, is_stray
    FROM grouped_assets ga
    WHERE NOT ga.is_stray
       OR NOT EXISTS (SELECT 1 FROM public.style_groups sg WHERE sg.sku = ga.sku)
    ORDER BY sku, is_stray, id
  ),
  sku_representatives AS (
    SELECT br.sku,
      a.relative_path, a.is_licensed, a.licensor_id, a.licensor_code, a.licensor_name,
      a.property_id, a.property_code, a.property_name, a.product_category,
      a.division_code, a.division_name, a.mg01_code, a.mg01_name,
      a.mg02_code, a.mg02_name, a.mg03_code, a.mg03_name, a.size_code, a.size_name
    FROM batch_representatives br
    -- Keep the stray fallback only if the whole style lacks a matching file.
    -- The path filter supports the trigram index; the key decides membership.
    JOIN public.assets a ON a.id = COALESCE(CASE WHEN br.is_stray THEN (
      SELECT other.id FROM public.assets other
      WHERE other.is_deleted = false
        AND other.relative_path LIKE '%' || br.sku || '/%'
        AND public.style_group_key_for_sku(other.relative_path) = br.sku
        AND (nullif(other.sku, '') IS NULL
          OR starts_with(upper(other.sku), upper(br.sku))
          OR starts_with(upper(br.sku), upper(other.sku)))
      ORDER BY other.id LIMIT 1
    ) END, br.id)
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
    WHERE (
         style_groups.folder_path      IS DISTINCT FROM COALESCE(EXCLUDED.folder_path, style_groups.folder_path)
      OR style_groups.is_licensed      IS DISTINCT FROM COALESCE(EXCLUDED.is_licensed, style_groups.is_licensed)
      OR style_groups.licensor_id      IS DISTINCT FROM COALESCE(EXCLUDED.licensor_id, style_groups.licensor_id)
      OR style_groups.licensor_code    IS DISTINCT FROM COALESCE(EXCLUDED.licensor_code, style_groups.licensor_code)
      OR style_groups.licensor_name    IS DISTINCT FROM COALESCE(EXCLUDED.licensor_name, style_groups.licensor_name)
      OR style_groups.property_id      IS DISTINCT FROM COALESCE(EXCLUDED.property_id, style_groups.property_id)
      OR style_groups.property_code    IS DISTINCT FROM COALESCE(EXCLUDED.property_code, style_groups.property_code)
      OR style_groups.property_name    IS DISTINCT FROM COALESCE(EXCLUDED.property_name, style_groups.property_name)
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
