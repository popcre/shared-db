-- Contract for #8156: the live backend role reads two columns of each table,
-- nothing else, and writes nothing.
do $contract$
declare
  v_table text; v_want text; v_got text;
begin
  for v_table, v_want in values
    ('dflow_prod.art_piece', 'art_description,id'),
    ('dflow_prod.style_review', 'description,id')
  loop
    select string_agg(a.attname, ',' order by a.attname collate "C") into v_got
      from pg_attribute a
     where a.attrelid = v_table::regclass and a.attnum > 0 and not a.attisdropped
       and has_column_privilege('designflow_prod_backend_grants', a.attrelid, a.attnum, 'SELECT');
    if v_got is distinct from v_want then
      raise exception 'designflow_prod_backend_grants reads the wrong columns of %: %', v_table, v_got;
    end if;
    if has_table_privilege('designflow_prod_backend_grants', v_table, 'INSERT,UPDATE,DELETE,TRUNCATE')
       or has_any_column_privilege('designflow_prod_backend_grants', v_table, 'INSERT,UPDATE') then
      raise exception 'designflow_prod_backend_grants can write %', v_table;
    end if;
    if not has_column_privilege('designflow_prod_backend_runtime', v_table, split_part(v_want, ',', 1), 'SELECT') then
      raise exception 'designflow_prod_backend_runtime does not inherit the read of %', v_table;
    end if;
  end loop;
end
$contract$;
