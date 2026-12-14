-- Contract test for 20261225172749_dflow_prod_item_master_submission_reads.sql
-- (shared-db#7667, claim #7684). Self-contained begin/rollback.
--
-- Verifies that designflow_prod_item_master_grants (inherited by
-- designflow_prod_item_master_runtime) has read-only SELECT and a permissive
-- SELECT-only RLS policy on public.sku_style_guide_links,
-- core.property_site_path, core.property, and core.licensor, with no write
-- privileges and no grant leakage to anon or designflow_prod_backend_runtime,
-- and that designflow_prod_item_master_runtime can execute both submission-
-- payload read queries without 42501 or RLS zero-row filtering.

begin;

do $a$
declare
  v_tbl text;
  v_priv text;
  v_schema text;
  v_table text;
  v_total int;
  v_matching int;
begin
  if not pg_has_role(
    'designflow_prod_item_master_runtime',
    'designflow_prod_item_master_grants',
    'USAGE'
  ) then
    raise exception 'A1 designflow_prod_item_master_runtime does not inherit designflow_prod_item_master_grants';
  end if;

  if not has_schema_privilege('designflow_prod_item_master_runtime', 'public', 'USAGE')
     or not has_schema_privilege('designflow_prod_item_master_runtime', 'core', 'USAGE')
     or has_schema_privilege('designflow_prod_item_master_runtime', 'core', 'CREATE') then
    raise exception 'A2 designflow_prod_item_master_runtime lacks expected USAGE-only schema privileges on public/core';
  end if;

  foreach v_tbl in array array[
    'public.sku_style_guide_links',
    'core.property_site_path',
    'core.property',
    'core.licensor'
  ] loop
    if not (select relrowsecurity from pg_class where oid = v_tbl::regclass) then
      raise exception 'A3 RLS is not enabled on %', v_tbl;
    end if;

    if not has_table_privilege('designflow_prod_item_master_grants', v_tbl, 'SELECT')
       or not has_table_privilege('designflow_prod_item_master_runtime', v_tbl, 'SELECT') then
      raise exception 'A4 item_master role lacks SELECT on %', v_tbl;
    end if;

    foreach v_priv in array array['INSERT', 'UPDATE', 'DELETE', 'TRUNCATE', 'REFERENCES', 'TRIGGER'] loop
      if has_table_privilege('designflow_prod_item_master_grants', v_tbl, v_priv)
         or has_table_privilege('designflow_prod_item_master_runtime', v_tbl, v_priv) then
        raise exception 'A5 item_master role unexpectedly holds % on %', v_priv, v_tbl;
      end if;
    end loop;

    if has_table_privilege('anon', v_tbl, 'SELECT') then
      raise exception 'A6 anon unexpectedly holds SELECT on %', v_tbl;
    end if;

    if to_regrole('designflow_prod_backend_runtime') is not null
       and has_table_privilege('designflow_prod_backend_runtime', v_tbl, 'SELECT') then
      raise exception 'A7 designflow_prod_backend_runtime unexpectedly holds SELECT on %', v_tbl;
    end if;

    v_schema := split_part(v_tbl, '.', 1);
    v_table := split_part(v_tbl, '.', 2);

    select count(*),
           count(*) filter (
             where p.policyname = 'dflow_prod_item_master_read'
               and p.cmd = 'SELECT'
               and p.permissive = 'PERMISSIVE'
               and p.roles = array['designflow_prod_item_master_grants']::name[]
               and p.qual = 'true'
           )
      into v_total, v_matching
      from pg_policies p
     where p.schemaname = v_schema
       and p.tablename = v_table
       and 'designflow_prod_item_master_grants' = any(p.roles);

    if v_total <> 1 or v_matching <> 1 then
      raise exception 'A8 expected exactly one SELECT-only dflow_prod_item_master_read policy on %, got total=% matching=%',
        v_tbl, v_total, v_matching;
    end if;
  end loop;
end
$a$;

do $b$
declare
  v_lic_id uuid;
  v_lic_code text;
  v_prop_id uuid;
  v_site_prop text;
  v_site_char text;
  v_sg_label text;
begin
  -- Seed synthetic rows inside this rolled-back transaction so live RLS reads
  -- prove non-zero visibility under designflow_prod_item_master_runtime.
  select id, code into v_lic_id, v_lic_code
  from core.licensor
  where code is not null
  limit 1;

  if v_lic_id is null then
    if to_regprocedure('public.ci_authorize_licensing_contract_test()') is not null then
      perform public.ci_authorize_licensing_contract_test();
    end if;
    insert into core.licensor (code, name)
    values ('ZZ7667L', 'ZZ7667 Synthetic Licensor')
    returning id, code into v_lic_id, v_lic_code;
  end if;

  insert into core.property (licensor_id, code, name)
  values (v_lic_id, 'ZZ7667P', 'ZZ7667 Synthetic Property')
  returning id into v_prop_id;

  insert into core.property_site_path (
    property_id,
    licensor_site,
    site_property_name,
    site_property_id,
    site_character_name,
    site_character_id,
    ordinal,
    source_evidence,
    is_current
  )
  values (
    v_prop_id,
    'disney_opa',
    'ZZ7667 Site Property',
    'zz-prop-1',
    'ZZ7667 Site Character',
    'zz-char-1',
    1,
    'zz7667 synthetic contract test',
    true
  );

  insert into public.sku_style_guide_links (
    sku,
    file_name,
    source_system,
    source_style_guide_key,
    style_guide_label,
    match_method,
    match_confidence,
    matched_asset_count
  )
  values (
    'ZZ7667-SKU',
    'ZZ7667_Guide.pdf',
    'zz7667_test',
    'zz7667_guide',
    'ZZ7667 Synthetic Style Guide',
    'filename_exact',
    1.0,
    1
  );

  begin
    set local role designflow_prod_item_master_runtime;
  exception when insufficient_privilege then
    raise warning 'B NOT EXERCISED: % cannot SET ROLE designflow_prod_item_master_runtime; A-section assertions only', current_user;
    return;
  end;

  -- Exact join shape executed by designflow-item-master GET /detail/submission-payload/:itemId
  select psp.site_property_name, psp.site_character_name
    into v_site_prop, v_site_char
    from core.property_site_path psp
    inner join core.property cp on cp.id = psp.property_id
    inner join core.licensor cl on cl.id = cp.licensor_id
   where cl.code = v_lic_code
     and cp.code = 'ZZ7667P'
     and psp.licensor_site = 'disney_opa'
     and psp.is_current = true
   order by psp.ordinal asc, psp.site_property_name asc, psp.site_character_name asc nulls first
   limit 1;

  if v_site_prop is distinct from 'ZZ7667 Site Property'
     or v_site_char is distinct from 'ZZ7667 Site Character' then
    raise exception 'B1 designflow_prod_item_master_runtime failed to read joined core.property_site_path row (got prop=%, char=%)',
      v_site_prop, v_site_char;
  end if;

  -- Exact lookup shape executed by designflow-item-master GET /detail/submission-payload/:itemId
  select style_guide_label
    into v_sg_label
    from public.sku_style_guide_links
   where sku in ('ZZ7667-SKU', upper('ZZ7667-SKU'))
   limit 1;

  if v_sg_label is distinct from 'ZZ7667 Synthetic Style Guide' then
    raise exception 'B2 designflow_prod_item_master_runtime failed to read public.sku_style_guide_links row (got %)',
      v_sg_label;
  end if;

  -- Verify writes are refused under the runtime role.
  begin
    delete from public.sku_style_guide_links where sku = 'ZZ7667-SKU';
    raise exception 'B3 designflow_prod_item_master_runtime unexpectedly deleted from public.sku_style_guide_links';
  exception when insufficient_privilege then null; end;

  begin
    delete from core.property_site_path where property_id = v_prop_id;
    raise exception 'B4 designflow_prod_item_master_runtime unexpectedly deleted from core.property_site_path';
  exception when insufficient_privilege then null; end;
end
$b$;

rollback;
