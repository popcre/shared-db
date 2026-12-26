-- Customs Product Types (popcre/designflow-item-master#564, migration 20261226175500).
-- Every value is invented. Runs in one transaction and rolls back.

begin;

create temporary table t_ids (k text primary key, id bigint) on commit drop;

-- Runs one statement and demands exactly this error code.
create function pg_temp.must_fail(p_sql text, p_code text, p_what text) returns void as $fn$
declare got text := 'no error';
begin
  begin
    execute p_sql;
  exception when others then
    got := sqlstate;
  end;
  if got <> p_code then
    raise exception 'FAIL %: expected %, got %', p_what, p_code, got;
  end if;
end $fn$ language plpgsql;

with p as (
  insert into dflow_prod.product_type (name, search_terms, status, source)
  values ('zz customs test type A', 'zz', 'draft', 'manual'),
         ('zz customs test type B', 'zz', 'draft', 'manual')
  returning id, name)
insert into t_ids select right(name, 1), id from p;

with c as (
  insert into dflow_prod.customs_product_type (name, created_during, created_by)
  values ('zz framed wall art', 'hts_lookup', 1) returning id)
insert into t_ids select 'name', id from c;

-- A new name waits for approval, and cannot claim one without an approver.
do $$
begin
  if (select status from dflow_prod.customs_product_type where id = (select id from t_ids where k = 'name')) <> 'awaiting_approval' then
    raise exception 'FAIL a new name must await approval';
  end if;
end $$;
select pg_temp.must_fail($q$insert into dflow_prod.customs_product_type (name, created_during, created_by, status) values ('zz other', 'hts_lookup', 1, 'approved')$q$, '23514', 'approved without an approver');
select pg_temp.must_fail($q$insert into dflow_prod.customs_product_type (name, created_during, created_by) values ('  ZZ  Framed   wall ART ', 'hts_lookup', 1)$q$, '23505', 'same name, other capitals and spaces');
select pg_temp.must_fail($q$insert into dflow_prod.customs_product_type (name, created_during, created_by) values ('   ', 'hts_lookup', 1)$q$, '23514', 'blank name');
select pg_temp.must_fail($q$insert into dflow_prod.customs_product_type (name, created_during, created_by) values (repeat('z', 201), 'hts_lookup', 1)$q$, '23514', 'name too long');

-- Two product types and one item share the same name.
insert into dflow_prod.product_type_customs_map (product_type_id, need, customs_product_type_id, updated_by)
select id, 'needed', (select id from t_ids where k = 'name'), 1 from t_ids where k in ('A', 'B');
insert into dflow_prod.product_type_customs_map (item_ref, need, customs_product_type_id, updated_by)
select 'rfqItem:999999999', 'needed', id, 1 from t_ids where k = 'name';

select pg_temp.must_fail($q$insert into dflow_prod.product_type_customs_map (product_type_id, need, updated_by) select id, 'needed', 1 from t_ids where k = 'A'$q$, '23505', 'second row for one type');
select pg_temp.must_fail($q$insert into dflow_prod.product_type_customs_map (item_ref, need, updated_by) values ('rfqItem:999999999', 'needed', 1)$q$, '23505', 'second row for one item');
select pg_temp.must_fail($q$insert into dflow_prod.product_type_customs_map (need, updated_by) values ('needed', 1)$q$, '23514', 'row for nothing');
select pg_temp.must_fail($q$insert into dflow_prod.product_type_customs_map (item_ref, need, updated_by) values ('item:0', 'needed', 1)$q$, '23514', 'bad item reference');
select pg_temp.must_fail($q$insert into dflow_prod.product_type_customs_map (item_ref, need, updated_by) values ('item:999999998', 'not_needed', 1)$q$, '23514', 'not needed, nobody decided');
select pg_temp.must_fail($q$insert into dflow_prod.product_type_customs_map (item_ref, need, customs_product_type_id, decided_by, decided_at, updated_by) select 'item:999999998', 'not_needed', id, 1, now(), 1 from t_ids where k = 'name'$q$, '23514', 'not needed, with a name');
select pg_temp.must_fail($q$update dflow_prod.product_type_customs_map set approved_by = 1, approved_at = now() where item_ref = 'rfqItem:999999999'$q$, '23514', 'approval without checked facts');
select pg_temp.must_fail($q$update dflow_prod.product_type_customs_map set approved_by = 1, basis = '[{"fact":"zz"}]' where item_ref = 'rfqItem:999999999'$q$, '23514', 'approver without a time');
select pg_temp.must_fail($q$insert into dflow_prod.product_type_customs_map (item_ref, need, approved_by, approved_at, basis, updated_by) values ('item:999999998', 'needed', 1, now(), '[{"fact":"zz"}]', 1)$q$, '23514', 'approval without a name');
select pg_temp.must_fail($q$delete from dflow_prod.customs_product_type where id = (select id from t_ids where k = 'name')$q$, '23503', 'delete a name in use');

-- Approving works, and history keeps the row as it was.
update dflow_prod.customs_product_type
  set status = 'approved', approved_by = 2, approved_at = now()
  where id = (select id from t_ids where k = 'name');
update dflow_prod.product_type_customs_map
  set approved_by = 2, approved_at = now(), basis = '[{"fact":"zz","source":"tech_pack"}]'
  where item_ref = 'rfqItem:999999999';
delete from dflow_prod.product_type where id = (select id from t_ids where k = 'B');

do $$
begin
  if (select count(*) from dflow_prod.customs_product_type_history h join t_ids t on t.id = h.id and t.k = 'name'
      where h.status = 'awaiting_approval') <> 1 then
    raise exception 'FAIL name history';
  end if;
  if (select count(*) from dflow_prod.product_type_customs_map_history
      where item_ref = 'rfqItem:999999999' and approved_by is null) <> 1 then
    raise exception 'FAIL mapping history';
  end if;
  if (select count(*) from dflow_prod.product_type_customs_map_history h join t_ids t on t.id = h.product_type_id and t.k = 'B') <> 1 then
    raise exception 'FAIL history of a mapping removed with its type';
  end if;
end $$;

-- The history table must have every column of its source, or the audit fails.
do $$
declare missing text;
begin
  select string_agg(a.attrelid::regclass || '.' || a.attname, ', ') into missing
  from pg_attribute a
  join (values ('customs_product_type'), ('product_type_customs_map'), ('mg_combination_description')) v(t)
    on a.attrelid = ('dflow_prod.' || v.t)::regclass
  where a.attnum > 0 and not a.attisdropped
    and not exists (select 1 from pg_attribute h
      where h.attrelid = ('dflow_prod.' || v.t || '_history')::regclass
        and h.attname = a.attname and h.atttypid = a.atttypid and not h.attisdropped);
  if missing is not null then
    raise exception 'FAIL not in history: %', missing;
  end if;
end $$;

-- Who may do what.
do $$
declare
  im constant text := 'designflow_prod_item_master_grants';
  be constant text := 'designflow_prod_backend_grants';
  t text;
begin
  foreach t in array array['dflow_prod.customs_product_type', 'dflow_prod.product_type_customs_map'] loop
    if not has_table_privilege(im, t, 'select') or not has_table_privilege(im, t, 'insert')
       or not has_table_privilege(im, t, 'update') then
      raise exception 'FAIL item service cannot write %', t;
    end if;
    if not has_table_privilege(be, t, 'select') or has_table_privilege(be, t, 'insert')
       or has_table_privilege(be, t, 'update') or has_table_privilege(be, t, 'delete') then
      raise exception 'FAIL backend must only read %', t;
    end if;
    if has_table_privilege('anon', t, 'select') or has_table_privilege('authenticated', t, 'select') then
      raise exception 'FAIL % is open to browser roles', t;
    end if;
    if has_table_privilege(im, t || '_history', 'update') or has_table_privilege(im, t || '_history', 'delete') then
      raise exception 'FAIL %_history can be changed', t;
    end if;
  end loop;
  foreach t in array array['dflow_prod.product_type', 'dflow_prod.item_description_parts'] loop
    if not has_table_privilege(be, t, 'select') or has_table_privilege(be, t, 'insert')
       or has_table_privilege(be, t, 'update') or has_table_privilege(be, t, 'delete') then
      raise exception 'FAIL backend must only read %', t;
    end if;
  end loop;
  if has_table_privilege(im, 'dflow_prod.customs_product_type', 'delete') then
    raise exception 'FAIL a name must be retired, not deleted';
  end if;
end $$;

rollback;
