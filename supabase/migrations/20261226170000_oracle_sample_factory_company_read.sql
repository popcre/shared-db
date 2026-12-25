-- #8267: Order numbers are unique only within a company. Roll back by
-- revoking these two column grants. Preview may lack either table.
do $$
begin
  perform set_config('lock_timeout', '5s', true);
  if to_regclass('dflow_prod."ProdOrderDetail"') is not null then
    grant select ("CompanyCode") on dflow_prod."ProdOrderDetail" to oracle_directory_reader;
  end if;
  if to_regclass('dflow_prod."ProdOrderHeader"') is not null then
    grant select ("companyCode") on dflow_prod."ProdOrderHeader" to oracle_directory_reader;
  end if;
end $$;
