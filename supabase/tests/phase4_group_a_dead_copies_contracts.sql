-- Contract test for #4253 / popcre/designflow-data-syncing#356 Phase 4 Group A:
-- 6 dead same-name core tables are archived to archive.*_356 (ai_readonly_reader
-- SELECT only on the 5 non-secret archives; denied on archive.core_vendor_356
-- because it carries vendor_passw) and dropped from core.
begin;

do $p4a$
declare
  v_targets text[] := array[
    'core.age_group',
    'core.art_types',
    'core.artist_types',
    'core."externalVendor"',
    'core.vendor',
    'core."vendorGroup"'
  ];
  v_archives text[] := array[
    'archive.core_age_group_356',
    'archive.core_art_types_356',
    'archive.core_artist_types_356',
    'archive.core_external_vendor_356',
    'archive.core_vendor_356',
    'archive.core_vendor_group_356'
  ];
  v_t text;
  v_role text;
  v_priv text;
begin
  foreach v_t in array v_targets loop
    if to_regclass(v_t) is not null then
      raise exception 'phase4-A contract: % still exists', v_t;
    end if;
  end loop;
  foreach v_t in array v_archives loop
    if to_regclass(v_t) is null then
      raise exception 'phase4-A contract: archive % is missing', v_t;
    end if;
    foreach v_role in array array['anon', 'authenticated', 'service_role'] loop
      foreach v_priv in array array['SELECT', 'INSERT', 'UPDATE', 'DELETE'] loop
        if has_table_privilege(v_role, v_t, v_priv) then
          raise exception 'phase4-A contract: % still holds % on %', v_role, v_priv, v_t;
        end if;
      end loop;
    end loop;
    if v_t = 'archive.core_vendor_356' then
      if has_table_privilege('ai_readonly_reader', v_t, 'SELECT')
         or has_any_column_privilege('ai_readonly_reader', v_t, 'SELECT') then
        raise exception 'phase4-A contract: ai_readonly_reader can read %', v_t;
      end if;
    else
      if not has_table_privilege('ai_readonly_reader', v_t, 'SELECT') then
        raise exception 'phase4-A contract: ai_readonly_reader lacks SELECT on %', v_t;
      end if;
    end if;
  end loop;
end $p4a$;

rollback;
