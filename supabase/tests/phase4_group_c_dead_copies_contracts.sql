-- Contract test for #4253 / popcre/designflow-data-syncing#356 Phase 4 Group C:
-- 7 empty dead same-name sample tables are dropped from schema plm (no empty
-- archive copies).
begin;

do $p4c$
declare
  v_targets text[] := array[
    'plm.sample_attachment',
    'plm.sample_comments',
    'plm.sample_event',
    'plm.sample_shipment_item',
    'plm.sample',
    'plm.sample_box',
    'plm.sample_factory_group'
  ];
  v_t text;
begin
  foreach v_t in array v_targets loop
    if to_regclass(v_t) is not null then
      raise exception 'phase4-C contract: % still exists', v_t;
    end if;
  end loop;
end $p4c$;

rollback;
