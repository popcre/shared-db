-- Contract for migration 20261226165710: oracle_directory_reader reads only the
-- named columns of these DesignFlow tables/view, and writes none.
-- CI loads the dflow_prod tables after the migrations, when its guards have
-- already skipped them. Replay 20261226163600 and apply 20261226165710's grants
-- directly; skip policy creation when dflow_prod."externalVendor" is a view
-- (#4253 / designflow-data-syncing#356 step 3B).
\ir ../migrations/20261226163600_oracle_designflow_live_licensing_read.sql

do $replay$
begin
  if to_regnamespace('dflow_prod') is null then
    return;
  end if;

  if to_regclass('dflow_prod."itemHeader"') is not null then
    grant select (udf_merchgroup01_id, udf_merchgroup02_id, lic_vendor_sent_date)
      on dflow_prod."itemHeader" to oracle_directory_reader;
  end if;

  if to_regclass('dflow_prod."merchGroup"') is not null then
    grant select (mg_id, mg_desc, "mgCategory")
      on dflow_prod."merchGroup" to oracle_directory_reader;
    drop policy if exists oracle_directory_reader_read on dflow_prod."merchGroup";
    create policy oracle_directory_reader_read on dflow_prod."merchGroup"
      for select to oracle_directory_reader using (true);
  end if;

  if to_regclass('dflow_prod."ProdOrderDetail"') is not null then
    grant select ("itemNo", "prodOrderNo")
      on dflow_prod."ProdOrderDetail" to oracle_directory_reader;
    drop policy if exists oracle_directory_reader_read on dflow_prod."ProdOrderDetail";
    create policy oracle_directory_reader_read on dflow_prod."ProdOrderDetail"
      for select to oracle_directory_reader using (true);
  end if;

  if to_regclass('dflow_prod."ProdOrderHeader"') is not null then
    grant select ("prodOrderNo", "vendorCode")
      on dflow_prod."ProdOrderHeader" to oracle_directory_reader;
    drop policy if exists oracle_directory_reader_read on dflow_prod."ProdOrderHeader";
    create policy oracle_directory_reader_read on dflow_prod."ProdOrderHeader"
      for select to oracle_directory_reader using (true);
  end if;

  if to_regclass('dflow_prod."externalVendor"') is not null then
    grant select ("companyCode", "vendorCode", "vendorDesc")
      on dflow_prod."externalVendor" to oracle_directory_reader;
    if (select relkind from pg_class where oid = 'dflow_prod."externalVendor"'::regclass) = 'r' then
      drop policy if exists oracle_directory_reader_read on dflow_prod."externalVendor";
      create policy oracle_directory_reader_read on dflow_prod."externalVendor"
        for select to oracle_directory_reader using (true);
    end if;
  end if;
end
$replay$;

do $contract$
declare
  r record;
  t text;
  v_kind char;
begin
  for r in select * from (values
    ('itemHeader', 'udf_merchgroup01_id'), ('itemHeader', 'udf_merchgroup02_id'),
    ('itemHeader', 'lic_vendor_sent_date'),
    ('merchGroup', 'mg_id'), ('merchGroup', 'mg_desc'), ('merchGroup', 'mgCategory'),
    ('ProdOrderDetail', 'itemNo'), ('ProdOrderDetail', 'prodOrderNo'),
    ('ProdOrderHeader', 'prodOrderNo'), ('ProdOrderHeader', 'vendorCode'),
    ('externalVendor', 'companyCode'), ('externalVendor', 'vendorCode'),
    ('externalVendor', 'vendorDesc')) v(tbl, col)
  loop
    t := format('dflow_prod.%I', r.tbl);
    continue when to_regclass(t) is null;
    if not has_column_privilege('oracle_directory_reader', t, r.col, 'SELECT') then
      raise exception 'oracle_directory_reader cannot read %.%', t, r.col;
    end if;
    if has_table_privilege('oracle_directory_reader', t, 'SELECT') then
      raise exception 'oracle_directory_reader reads all of %', t;
    end if;
    if has_table_privilege('oracle_directory_reader', t, 'INSERT,UPDATE,DELETE,TRUNCATE')
       or has_any_column_privilege('oracle_directory_reader', t, 'INSERT,UPDATE') then
      raise exception 'oracle_directory_reader can write %', t;
    end if;
    select relkind into v_kind from pg_class where oid = t::regclass;
    if v_kind = 'r' then
      if (select count(*) from pg_policies p
           where p.schemaname = 'dflow_prod' and p.tablename = r.tbl and p.cmd = 'SELECT'
             and p.policyname = 'oracle_directory_reader_read' and p.qual = 'true'
             and p.roles = '{oracle_directory_reader}') <> 1 then
        raise exception 'expected one read policy for oracle_directory_reader on %', t;
      end if;
    elsif r.tbl = 'externalVendor' and v_kind = 'v' then
      if (select count(*) from pg_policies p
           where p.schemaname = 'dflow_prod' and p.tablename = r.tbl) <> 0 then
        raise exception 'expected zero policies on view %', t;
      end if;
    end if;
  end loop;
end
$contract$;
