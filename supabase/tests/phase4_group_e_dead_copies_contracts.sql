-- Contract test for #4253 / popcre/designflow-data-syncing#356 Phase 4 Group E:
-- 3 heavy dead same-name plm tables are archived to archive.*_356
-- (ai_readonly_reader SELECT only) and dropped child-before-parent; 1 empty
-- table is dropped without an empty archive copy.
begin;

do $p4e$
declare
  v_targets text[] := array[
    'plm.item_prod_order_detail_associations',
    'plm."ProdOrderDetail"',
    'plm."itemDetail"',
    'plm."productUserAssignment"'
  ];
  v_archives text[] := array[
    'archive.plm_item_prod_order_detail_associations_356',
    'archive.plm_prod_order_detail_356',
    'archive.plm_item_detail_356'
  ];
  v_t text;
  v_role text;
  v_priv text;
begin
  foreach v_t in array v_targets loop
    if to_regclass(v_t) is not null then
      raise exception 'phase4-E contract: % still exists', v_t;
    end if;
  end loop;
  foreach v_t in array v_archives loop
    if to_regclass(v_t) is null then
      raise exception 'phase4-E contract: archive % is missing', v_t;
    end if;
    foreach v_role in array array['anon', 'authenticated', 'service_role'] loop
      foreach v_priv in array array['SELECT', 'INSERT', 'UPDATE', 'DELETE'] loop
        if has_table_privilege(v_role, v_t, v_priv) then
          raise exception 'phase4-E contract: % still holds % on %', v_role, v_priv, v_t;
        end if;
      end loop;
    end loop;
    if not has_table_privilege('ai_readonly_reader', v_t, 'SELECT') then
      raise exception 'phase4-E contract: ai_readonly_reader lacks SELECT on %', v_t;
    end if;
  end loop;
end $p4e$;

rollback;
