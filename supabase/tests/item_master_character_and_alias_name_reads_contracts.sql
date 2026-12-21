-- #7926: item-master reads only the name/alias column of these four tables,
-- sees every row through row security, and never writes.
begin;

do $test$
declare
  x record;
  a record;
  v_policies int;
begin
  for x in select * from (values
      ('core.character', 'name'),
      ('core.character_alias', 'alias'),
      ('core.licensor_alias', 'alias'),
      ('core.property_alias', 'alias')
    ) v(t, col) loop
    for a in select attname from pg_attribute
        where attrelid = x.t::regclass and attnum > 0 and not attisdropped loop
      if has_column_privilege('designflow_prod_item_master_grants', x.t, a.attname, 'SELECT') <> (a.attname = x.col) then
        raise exception 'item-master SELECT on %.% is wrong', x.t, a.attname;
      end if;
    end loop;
    if has_table_privilege('designflow_prod_item_master_grants', x.t, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER')
       or has_any_column_privilege('designflow_prod_item_master_grants', x.t, 'INSERT, UPDATE, REFERENCES') then
      raise exception 'item-master gained a table-wide read or a write on %', x.t;
    end if;
    select count(*) into v_policies from pg_policies
     where format('%I.%I', schemaname, tablename)::regclass = x.t::regclass
       and policyname = 'dflow_prod_item_master_read' and cmd = 'SELECT' and permissive = 'PERMISSIVE'
       and roles = array['designflow_prod_item_master_grants']::name[] and qual = 'true';
    if v_policies <> 1 then
      raise exception 'item-master read policy missing or changed on %', x.t;
    end if;
  end loop;
end
$test$;

-- The query licensingNames() runs, as the granted role: no 42501, no hidden rows.
do $query$
declare
  v_all bigint;
  v_seen bigint;
begin
  select count(*) into v_all from (
    select name as n from core.licensor union select name from core.property union select name from core.character
    union select alias from core.licensor_alias union select alias from core.property_alias
    union select alias from core.character_alias) q;

  if not pg_has_role(current_user, 'designflow_prod_item_master_grants', 'SET') then
    execute format('grant designflow_prod_item_master_grants to %I with set true', current_user);
  end if;
  set local role designflow_prod_item_master_grants;
  select count(*) into v_seen from (
    select name as n from core.licensor union select name from core.property union select name from core.character
    union select alias from core.licensor_alias union select alias from core.property_alias
    union select alias from core.character_alias) q;
  reset role;

  if v_seen <> v_all then
    raise exception 'item-master sees % of % licensing names', v_seen, v_all;
  end if;
end
$query$;

rollback;
