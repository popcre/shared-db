-- Contract test for #4253 / popcre/designflow-data-syncing#356 Phase 4 Group B:
-- 9 non-empty dead same-name plm tables are archived to archive.*_356
-- (ai_readonly_reader SELECT only) and dropped; 2 empty tables are dropped
-- without empty archive copies.
begin;

do $p4b$
declare
  v_targets text[] := array[
    'plm."StandardizedDetail"',
    'plm."StandardizedGroup"',
    'plm."StandardizedProductElement"',
    'plm."StandardizedProductType"',
    'plm."StandardizedSize"',
    'plm."StandardizedVendor"',
    'plm."StandardizedVersion"',
    'plm."itemDepth"',
    'plm."itemSize"',
    'plm."StandardizedProductElementValue"',
    'plm."itemType"'
  ];
  v_archives text[] := array[
    'archive.plm_standardized_detail_356',
    'archive.plm_standardized_group_356',
    'archive.plm_standardized_product_element_356',
    'archive.plm_standardized_product_type_356',
    'archive.plm_standardized_size_356',
    'archive.plm_standardized_vendor_356',
    'archive.plm_standardized_version_356',
    'archive.plm_item_depth_356',
    'archive.plm_item_size_356'
  ];
  v_t text;
  v_role text;
  v_priv text;
begin
  foreach v_t in array v_targets loop
    if to_regclass(v_t) is not null then
      raise exception 'phase4-B contract: % still exists', v_t;
    end if;
  end loop;
  foreach v_t in array v_archives loop
    if to_regclass(v_t) is null then
      raise exception 'phase4-B contract: archive % is missing', v_t;
    end if;
    foreach v_role in array array['anon', 'authenticated', 'service_role'] loop
      foreach v_priv in array array['SELECT', 'INSERT', 'UPDATE', 'DELETE'] loop
        if has_table_privilege(v_role, v_t, v_priv) then
          raise exception 'phase4-B contract: % still holds % on %', v_role, v_priv, v_t;
        end if;
      end loop;
    end loop;
    if not has_table_privilege('ai_readonly_reader', v_t, 'SELECT') then
      raise exception 'phase4-B contract: ai_readonly_reader lacks SELECT on %', v_t;
    end if;
  end loop;
end $p4b$;

rollback;
