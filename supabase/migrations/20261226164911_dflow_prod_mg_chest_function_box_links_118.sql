-- Claim (see PR "Work issue" line). DATA ONLY, PRODUCTION SCHEMA dflow_prod, no structure change.
-- popcre/designflow-data-syncing#118, popcre/designflow-item-master#440: offer two MG03 choices that
-- ColdLion already has (Storage, active) under three more MG02 parents. No new codes.
--   SP001 Soft storage > C1 Chest        (2770) > N1 Nonwoven   (template 2935)
--   EH001 Soft storage > C1 Chest        (3260) > N1 Nonwoven   (template 3428)
--   SP001 Hard storage > U2 Function Box (4614) > G2 Greyboard  (template 2908)
-- Approved by Albert Hazan, December 30, 2026, 2:20 PM EST: "if those products exist and they belong in
-- those MG03s then we need to add them". Checked per division: real products exist for these three.
-- EH001 Function Box > Greyboard is left out: no generic greyboard function box exists.
-- Each MG03 row has one parent, so this adds three rows; no existing row is moved or changed.
-- Guards: pinned parents must still be active MG02 rows of that code and name under the pinned,
-- active MG01; refuses if the child already exists under the parent (any state); copies the
-- template row; post-check exactly one active, correct child per parent.
-- A database that holds none of the pinned parents is skipped with a NOTICE; holding some is refused.
-- Marker: "modUser" = 'claude-mg-link-118-20261230'.
-- Rollback (atomic, only while no item uses the rows):
--   begin;
--   lock table dflow_prod."itemHeader", dflow_prod."merchGroup" in share row exclusive mode;
--   do $r$ declare n int; begin
--     if exists (select 1 from dflow_prod."itemHeader" h join dflow_prod."merchGroup" m
--       on m.mg_id = h.udf_merchgroup03_id where m."modUser" = 'claude-mg-link-118-20261230')
--     then raise exception 'items use the #118 link rows; refusing'; end if;
--     delete from dflow_prod."merchGroup" where "modUser" = 'claude-mg-link-118-20261230'
--       and "mgTypeCode" = '03' and parent_id in (2770, 3260, 4614);
--     get diagnostics n = row_count;
--     if n <> 3 then raise exception 'expected 3 link rows, found %', n; end if;
--   end $r$;
--   commit;

set lock_timeout = '5s';
set statement_timeout = '2min';

do $$
declare
  spec record;
  tpl record;
  present int;
  n int;
  mark constant text := 'claude-mg-link-118-20261230';
begin
  if to_regclass('dflow_prod."merchGroup"') is null then
    raise notice '#118 chest links: dflow_prod."merchGroup" absent; nothing to do';
    return;
  end if;

  select count(*) into present from dflow_prod."merchGroup" where mg_id in (2770, 3260, 4614);
  if present = 0 then
    raise notice '#118 chest links: no pinned DesignFlow production parent exists here; skipped';
    return;
  elsif present <> 3 then
    raise exception '#118 chest links: only % of 3 pinned parents exist; refusing', present;
  end if;

  for spec in
    select * from (values
      ('SP001', 2742, 'N', 2770, 'C1', 'Chest',        'N1', 'Nonwoven',  2935),
      ('EH001', 3230, 'N', 3260, 'C1', 'Chest',        'N1', 'Nonwoven',  3428),
      ('SP001', 2743, 'P', 4614, 'U2', 'Function Box', 'G2', 'Greyboard', 2908)
    ) v(div, mg01_id, mg01_code, pid, mg02_code, mg02, code, descr, tpl_id)
  loop
    perform 1
      from dflow_prod."merchGroup" m2
      join dflow_prod."merchGroup" m1 on m1.mg_id = m2.parent_id
     where m2.mg_id = spec.pid and m2."divisionCode_fk" = spec.div and m2."mgTypeCode" = '02'
       and m2.is_active and m2.mg_code = spec.mg02_code and trim(m2.mg_desc) = spec.mg02
       and m1.mg_id = spec.mg01_id and m1."divisionCode_fk" = spec.div and m1."mgTypeCode" = '01'
       and m1.is_active and m1.mg_code = spec.mg01_code
       for update of m2, m1;
    if not found then
      raise exception '#118 chest links: parent % is no longer active % % %; refusing',
        spec.pid, spec.div, spec.mg02_code, spec.mg02;
    end if;

    if exists (select 1 from dflow_prod."merchGroup"
                where parent_id = spec.pid and "mgTypeCode" = '03'
                  and (mg_code = spec.code or trim(mg_desc) = spec.descr)) then
      raise exception '#118 chest links: parent % already has a % % child; refusing', spec.pid, spec.code, spec.descr;
    end if;

    select * into tpl from dflow_prod."merchGroup"
     where mg_id = spec.tpl_id and "companyCode_fk" = 'EDGEHOME' and "divisionCode_fk" = spec.div
       and "mgTypeCode" = '03' and mg_code = spec.code and trim(mg_desc) = spec.descr
       and "mgCategory" = 'Storage' and is_active
       for share;
    if not found then
      raise exception '#118 chest links: template % is not active % Storage % %; refusing',
        spec.tpl_id, spec.div, spec.code, spec.descr;
    end if;

    insert into dflow_prod."merchGroup"
      (mg_code, mg_desc, "ItemNoCode", "mgTypeCode", "createdTime", "createdUser", "modTime", "modUser",
       "companyCode_fk", "divisionCode_fk", "divisionCode_id_fk", "companyCode_id_fk", is_active, parent_id,
       "mgCode2", "mgCategory")
    values
      (tpl.mg_code, tpl.mg_desc, tpl."ItemNoCode", '03', tpl."createdTime", tpl."createdUser", tpl."modTime", mark,
       tpl."companyCode_fk", spec.div, tpl."divisionCode_id_fk", tpl."companyCode_id_fk", true, spec.pid,
       tpl."mgCode2", tpl."mgCategory");

    select count(*) into n from dflow_prod."merchGroup"
     where parent_id = spec.pid and "mgTypeCode" = '03' and mg_code = spec.code and is_active
       and "divisionCode_fk" = spec.div and "mgCategory" = 'Storage' and trim(mg_desc) = spec.descr;
    if n <> 1 then
      raise exception '#118 chest links: post-check parent % has % active % children', spec.pid, n, spec.code;
    end if;
  end loop;
end $$;
