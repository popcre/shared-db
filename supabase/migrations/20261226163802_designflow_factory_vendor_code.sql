-- derived-from: none
-- #4253, popcre/designflow-data-syncing#356 phase 3 (factories): one lookup for
-- "which ColdLion vendor codes belong to this DesignFlow factory".
-- It reads the shared factory links, so services stop matching a sign-in to a
-- code by the email in DesignFlow's own ColdLion copy (dflow_prod."externalVendor").
-- Owner, Albert Hazan, 2026-12-20: "no factory should ever see what another
-- factory is doing"; "Two people who work for the same factory are one factory
-- and see the same records."
--
-- Two links were missing on production: DesignFlow factory 99 is the ColdLion
-- vendor CNXYZ (its recent orders were all placed with that factory's sign-in),
-- and DesignFlow factory 75 is the retired vendor CNSUN (same address), which
-- five old orders still name.
-- Only links marked verified count. Six DesignFlow links were still 'probable'
-- (25, 53, 54, 57, 62, 74); the sourcing team's factory review of 2026-10-28
-- names the same ColdLion code for each, so they become verified here. The other
-- probable links (171, 177, 202, 207) stay out until someone confirms them.
-- Rollback: drop the view; archive.factory_4253_* hold the rows as they were.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '2min';

create view dflow_prod.factory_vendor_code with (security_barrier = true) as
select f.id as factory_id,
       code.source_id as vendor_code,
       exists (select 1 from coldlion.vendor v
                where v.company_code = 'EDGEHOME' and v.vendor_code = code.source_id
                  and upper(btrim(v.active)) = 'Y') as is_active
  from dflow_prod."Factory" f
  join core.factory_source_ref link
    on link.source_system = 'designflow_plm' and link.source_table = 'Factory' and link.source_id = f.id::text
   and link.confidence = 'verified'
  join core.factory_source_ref code
    on code.factory_id = link.factory_id and code.source_system = 'coldlion' and code.source_table = 'vendors'
   and code.confidence = 'verified';
comment on view dflow_prod.factory_vendor_code is
  'ColdLion vendor codes of each DesignFlow factory, from the verified shared factory links (#4253). Decides which production orders a factory sign-in may see: a factory missing here sees none. is_active follows ColdLion.';
revoke all on dflow_prod.factory_vendor_code from public, anon, authenticated, service_role;
grant select on dflow_prod.factory_vendor_code
  to designflow_prod_backend_grants, designflow_prod_item_master_grants, designflow_prod_tracking_grants;

do $links$
declare
  v_env text;
  v_duplicate constant uuid := 'b14da697-0d3c-4196-a8f0-bf25e3cea98b';
  v_survivor constant uuid := '644abc27-cddd-4bdd-8b0d-d1b758f2eb41';
  v_retired constant uuid := '4d73a5f3-ecea-4b2c-9715-5d17d8c07242';
begin
  select environment_name into v_env from plm.deployment_environment where singleton;
  if v_env is distinct from 'production qsllyeztdwjgirsysgai' then
    raise notice '#4253: not production; the two factory links are skipped';
    return;
  end if;
  if (select count(*) from core.factory_source_ref
       where (source_system, source_table, source_id, factory_id) in
             (('designflow_plm', 'Factory', '99', v_duplicate),
              ('coldlion', 'vendors', 'CNXYZ', v_survivor),
              ('designflow_plm', 'Factory', '75', v_retired))) <> 3
     or (select count(*) from core.factory_source_ref where factory_id in (v_duplicate, v_survivor)) <> 2
     or exists (select 1 from core.factory_source_ref where source_system = 'coldlion' and source_id = 'CNSUN') then
    raise exception '#4253: these factory links changed since 2026-12-24; review before running';
  end if;

  -- Everything else core.merge_factory moves was empty for both on 2026-12-24;
  -- stop rather than move a row the archive below would miss.
  if exists (select 1 from core.factory_alias where factory_id in (v_duplicate, v_survivor))
     or exists (select 1 from core.factory_approval_site where factory_id in (v_duplicate, v_survivor))
     or exists (select 1 from core.factory_approval_form where factory_id in (v_duplicate, v_survivor))
     or exists (select 1 from core.factory_approval_reminder where factory_id in (v_duplicate, v_survivor))
     or exists (select 1 from core.factory_representation where factory_id in (v_duplicate, v_survivor) or trading_company_id in (v_duplicate, v_survivor))
     or exists (select 1 from core.vendor_contact where factory_id in (v_duplicate, v_survivor))
     or exists (select 1 from plm.factory_management_profile where factory_id in (v_duplicate, v_survivor))
     or exists (select 1 from plm.factory_compliance_document where factory_id in (v_duplicate, v_survivor))
     or exists (select 1 from plm.production_order where factory_id in (v_duplicate, v_survivor))
     or exists (select 1 from plm.rfq_vendor where factory_id in (v_duplicate, v_survivor))
     or exists (select 1 from plm.style_tracker_item_bridge where factory_id in (v_duplicate, v_survivor))
     or exists (select 1 from crm.factory_ext where factory_id in (v_duplicate, v_survivor))
     or exists (select 1 from crm.opportunity where factory_id in (v_duplicate, v_survivor))
     or exists (select 1 from dam.factory_ext where factory_id in (v_duplicate, v_survivor))
     or exists (select 1 from pim.factory_ext where factory_id in (v_duplicate, v_survivor))
     or exists (select 1 from pim.product where factory_id in (v_duplicate, v_survivor))
     or exists (select 1 from pim.product_sample where factory_id in (v_duplicate, v_survivor)) then
    raise exception '#4253: these factories gained related rows since 2026-12-24; archive them first';
  end if;
  if (select count(*)
        from (values ('25', 'CNNDC'), ('53', 'INRYP'), ('54', 'CNGCH'), ('57', 'CNRUC'), ('62', 'CNJNC'), ('74', 'CNINT')) review(factory, vendor)
        join core.factory_source_ref d on d.source_system = 'designflow_plm' and d.source_table = 'Factory' and d.source_id = review.factory
        join core.factory_source_ref c on c.source_system = 'coldlion' and c.source_table = 'vendors' and c.source_id = review.vendor
         and c.factory_id = d.factory_id and c.confidence = 'verified') <> 6 then
    raise exception '#4253: a reviewed factory link no longer matches the factory review of 2026-10-28';
  end if;

  create table archive.factory_4253_row as
    select * from core.factory where id in (v_duplicate, v_survivor);
  create table archive.factory_4253_source_ref as
    select * from core.factory_source_ref where factory_id in (v_duplicate, v_survivor)
       or (source_system = 'designflow_plm' and source_table = 'Factory' and source_id in ('25', '53', '54', '57', '62', '74'));
  create table archive.factory_4253_approval as
    select * from core.factory_approval where factory_id in (v_duplicate, v_survivor);
  create table archive.factory_4253_category as
    select * from core.factory_product_category where factory_id in (v_duplicate, v_survivor);
  create table archive.factory_4253_rep as
    select * from core.factory_rep where factory_id in (v_duplicate, v_survivor);
  create table archive.factory_4253_login as
    select * from core.factory_vendor_login where factory_id in (v_duplicate, v_survivor);
  create table archive.factory_4253_erp_vendor as
    select * from plm.erp_vendor where factory_id in (v_duplicate, v_survivor);
  revoke all on archive.factory_4253_row, archive.factory_4253_source_ref, archive.factory_4253_approval,
    archive.factory_4253_category, archive.factory_4253_rep, archive.factory_4253_login, archive.factory_4253_erp_vendor
    from public, anon, authenticated, service_role;

  perform core.merge_factory(v_duplicate, v_survivor);
  update core.factory f set display_name = coalesce(f.display_name, old.display_name)
    from archive.factory_4253_row old where f.id = v_survivor and old.id = v_duplicate;

  insert into core.factory_source_ref (factory_id, source_system, source_table, source_id, source_code, confidence, raw)
  values (v_retired, 'coldlion', 'vendors', 'CNSUN', 'CNSUN', 'verified',
          jsonb_build_object('note', 'Retired ColdLion code kept for old production orders (#4253)'));

  update core.factory_source_ref
     set confidence = 'verified',
         raw = raw || jsonb_build_object('verified_by', 'sourcing factory review 2026-10-28 (#4253)')
   where source_system = 'designflow_plm' and source_table = 'Factory'
     and source_id in ('25', '53', '54', '57', '62', '74');

  if (select array_agg(factory_id || ':' || vendor_code order by factory_id)
        from dflow_prod.factory_vendor_code where factory_id in (75, 99)) is distinct from array['75:CNSUN', '99:CNXYZ'] then
    raise exception '#4253: the two factory links did not take effect';
  end if;
end $links$;
commit;
