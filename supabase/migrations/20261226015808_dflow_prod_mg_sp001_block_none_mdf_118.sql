-- Claim: popcre/shared-db#7963. DATA ONLY, PRODUCTION SCHEMA dflow_prod, no structure change.
-- popcre/designflow-data-syncing#118: add ColdLion's existing SP001 MG03 code M1 "MDF" (Tabletop)
-- under Block > None, as CW001 (4300 > 4301) and EH001 (4327 > 4328) already have it, so the 17
-- SP001 blocks moving from Block > Plain to Block > None in ColdLion resolve in the nightly sync.
-- No new code. Owner ruling: Albert Hazan, 2026-12-22, "have everything in Plain moved to None".
--   SP001 Block (2736) > None (6034) > M1 MDF  (template 2921, under Block > Plain 2760)
-- Guards: the pinned parent must still be the active SP001 "None" under 2736 Block; refuses if an
-- M1 child already exists under it; copies the existing template row; post-check exactly one.
-- A database that holds neither pinned row is skipped with a NOTICE; holding one is refused.
-- Marker: "modUser" = 'claude-mg-link-118-20261222'.
-- Rollback (atomic, only while no item uses the row):
--   begin;
--   do $r$ begin if exists (select 1 from dflow_prod."itemHeader" h join dflow_prod."merchGroup" m
--       on m.mg_id = h.udf_merchgroup03_id where m."modUser" = 'claude-mg-link-118-20261222')
--     then raise exception 'items use the #118 link row; refusing'; end if; end $r$;
--   delete from dflow_prod."merchGroup" where "modUser" = 'claude-mg-link-118-20261222'
--     and "mgTypeCode" = '03' and parent_id = 6034;  -- expect 1 row
--   commit;

set lock_timeout = '5s';
set statement_timeout = '2min';

do $$
declare
  par record;
  tpl record;
  present int;
  n int;
  mark constant text := 'claude-mg-link-118-20261222';
begin
  if to_regclass('dflow_prod."merchGroup"') is null then
    raise notice '#118 SP001 block link: dflow_prod."merchGroup" absent; nothing to do';
    return;
  end if;

  select count(*) into present from dflow_prod."merchGroup" where mg_id in (6034, 2921);
  if present = 0 then
    raise notice '#118 SP001 block link: neither pinned DesignFlow production row exists here; skipped';
    return;
  elsif present <> 2 then
    raise exception '#118 SP001 block link: only % of 2 pinned rows exist; refusing', present;
  end if;

  select m2.mg_id into par
    from dflow_prod."merchGroup" m2
    join dflow_prod."merchGroup" m1 on m1.mg_id = m2.parent_id
   where m2.mg_id = 6034 and m2."divisionCode_fk" = 'SP001' and m2."mgTypeCode" = '02'
     and m2.mg_code = '01' and m2.is_active and trim(m2.mg_desc) = 'None' and m2.parent_id = 2736
     and m1."divisionCode_fk" = 'SP001' and m1.is_active and trim(m1.mg_desc) = 'Block'
     for update of m2;
  if not found then
    raise exception '#118 SP001 block link: parent 6034 is no longer active SP001 Block > None; refusing';
  end if;

  if exists (select 1 from dflow_prod."merchGroup" where parent_id = 6034 and "mgTypeCode" = '03' and mg_code = 'M1') then
    raise exception '#118 SP001 block link: parent 6034 already has an M1 child; refusing';
  end if;

  select * into tpl from dflow_prod."merchGroup"
   where mg_id = 2921 and "divisionCode_fk" = 'SP001' and "mgTypeCode" = '03'
     and mg_code = 'M1' and trim(mg_desc) = 'MDF' and "mgCategory" = 'Tabletop' and is_active;
  if not found then
    raise exception '#118 SP001 block link: template 2921 is not active SP001 Tabletop M1 MDF; refusing';
  end if;

  insert into dflow_prod."merchGroup"
    (mg_code, mg_desc, "ItemNoCode", "mgTypeCode", "createdTime", "createdUser", "modTime", "modUser",
     "companyCode_fk", "divisionCode_fk", "divisionCode_id_fk", "companyCode_id_fk", is_active, parent_id,
     "mgCode2", "mgCategory")
  values
    (tpl.mg_code, tpl.mg_desc, tpl."ItemNoCode", '03', tpl."createdTime", tpl."createdUser", tpl."modTime", mark,
     tpl."companyCode_fk", 'SP001', tpl."divisionCode_id_fk", tpl."companyCode_id_fk", true, 6034,
     tpl."mgCode2", tpl."mgCategory");

  select count(*) into n from dflow_prod."merchGroup"
   where parent_id = 6034 and "mgTypeCode" = '03' and mg_code = 'M1' and is_active and trim(mg_desc) = 'MDF';
  if n <> 1 then
    raise exception '#118 SP001 block link: post-check found % active M1 children', n;
  end if;
end $$;
