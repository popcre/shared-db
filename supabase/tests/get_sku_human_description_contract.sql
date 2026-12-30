-- #8676: public.get_sku_human_description returns one product's description, to the service role only.
-- Run inside begin; ... rollback; by database-contract-tests. All values ZZTEST.
do $$
begin
  insert into dam.sku_human_description (sku, description, tracker_type, source_row_id)
  values ('ZZTEST-D1', 'zztest wall plaque', 'coldlion', gen_random_uuid());

  if has_function_privilege('anon', 'public.get_sku_human_description(text)', 'execute')
     or has_function_privilege('authenticated', 'public.get_sku_human_description(text)', 'execute') then
    raise exception '#8676: a signed-in or anonymous caller can execute the function';
  end if;

  set local role service_role;
  if public.get_sku_human_description('ZZTEST-D1') is distinct from 'zztest wall plaque' then
    raise exception '#8676: the description was not returned';
  end if;
  if public.get_sku_human_description('ZZTEST-NONE') is not null or public.get_sku_human_description(null) is not null then
    raise exception '#8676: an unknown style number returned a description';
  end if;
  reset role;
end;
$$;
