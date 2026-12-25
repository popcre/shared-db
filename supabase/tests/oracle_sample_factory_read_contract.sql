-- Contract for migration 20261226165710: oracle_directory_reader reads only the
-- named columns of these DesignFlow tables, and writes none.
-- CI loads the dflow_prod tables after the migrations, when its guards have
-- already skipped them. Replay the idempotent migrations before checking.
\ir ../migrations/20261226163600_oracle_designflow_live_licensing_read.sql
\ir ../migrations/20261226165710_oracle_sample_factory_read.sql
\ir ../migrations/20261226170000_oracle_sample_factory_company_read.sql

do $contract$
declare
  r record;
  t text;
begin
  for r in select * from (values
    ('itemHeader', 'udf_merchgroup01_id'), ('itemHeader', 'udf_merchgroup02_id'),
    ('itemHeader', 'lic_vendor_sent_date'),
    ('merchGroup', 'mg_id'), ('merchGroup', 'mg_desc'), ('merchGroup', 'mgCategory'),
    ('ProdOrderDetail', 'CompanyCode'), ('ProdOrderDetail', 'itemNo'), ('ProdOrderDetail', 'prodOrderNo'),
    ('ProdOrderHeader', 'companyCode'), ('ProdOrderHeader', 'prodOrderNo'), ('ProdOrderHeader', 'vendorCode'),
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
    if (select count(*) from pg_policies p
         where p.schemaname = 'dflow_prod' and p.tablename = r.tbl and p.cmd = 'SELECT'
           and p.policyname = 'oracle_directory_reader_read' and p.qual = 'true'
           and p.roles = '{oracle_directory_reader}') <> 1 then
      raise exception 'expected one read policy for oracle_directory_reader on %', t;
    end if;
  end loop;
end
$contract$;
