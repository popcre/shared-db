-- Contract test for #4253 / popcre/designflow-data-syncing#356 Phase 4 Group D:
-- 13 non-empty dead same-name plm small lookup tables are archived to
-- archive.*_356 (ai_readonly_reader SELECT only) and dropped; 7 empty tables
-- are dropped without empty archive copies. plm."UDFQuery" is kept.
begin;

do $p4d$
declare
  v_targets text[] := array[
    'plm."DesignTeamTimes"',
    'plm."FOBCountry"',
    'plm."FactoryTimes"',
    'plm."LicensingTime"',
    'plm."LicensingTimes"',
    'plm."ProductNickname"',
    'plm."RFQContainer"',
    'plm."RFQGroup"',
    'plm."RFQItemStatus"',
    'plm."RFQWhse"',
    'plm."SeasonCode"',
    'plm."deliveryLocation"',
    'plm."externalApi"',
    'plm."ContainerHeader"',
    'plm."DesignTeamTime"',
    'plm."OrderLeadTime"',
    'plm."ProdPaymentTerms"',
    'plm."ProdShipmentTransitTime"',
    'plm."RFQItemDivision"',
    'plm."ShippingPort"'
  ];
  v_archives text[] := array[
    'archive.plm_design_team_times_356',
    'archive.plm_fob_country_356',
    'archive.plm_factory_times_356',
    'archive.plm_licensing_time_356',
    'archive.plm_licensing_times_356',
    'archive.plm_product_nickname_356',
    'archive.plm_rfq_container_356',
    'archive.plm_rfq_group_356',
    'archive.plm_rfq_item_status_356',
    'archive.plm_rfq_whse_356',
    'archive.plm_season_code_356',
    'archive.plm_delivery_location_356',
    'archive.plm_external_api_356'
  ];
  v_t text;
  v_role text;
  v_priv text;
begin
  foreach v_t in array v_targets loop
    if to_regclass(v_t) is not null then
      raise exception 'phase4-D contract: % still exists', v_t;
    end if;
  end loop;
  foreach v_t in array v_archives loop
    if to_regclass(v_t) is null then
      raise exception 'phase4-D contract: archive % is missing', v_t;
    end if;
    foreach v_role in array array['anon', 'authenticated', 'service_role'] loop
      foreach v_priv in array array['SELECT', 'INSERT', 'UPDATE', 'DELETE'] loop
        if has_table_privilege(v_role, v_t, v_priv) then
          raise exception 'phase4-D contract: % still holds % on %', v_role, v_priv, v_t;
        end if;
      end loop;
    end loop;
    if not has_table_privilege('ai_readonly_reader', v_t, 'SELECT') then
      raise exception 'phase4-D contract: ai_readonly_reader lacks SELECT on %', v_t;
    end if;
  end loop;
  if to_regclass('plm."UDFQuery"') is null then
    raise exception 'phase4-D contract: plm."UDFQuery" must remain kept';
  end if;
end $p4d$;

rollback;
