-- crm_write policies agree with the CRM access check.
-- Reads and writes per person and table, on invented rows only. The whole file is one
-- transaction that ends in rollback, so nothing persists. Run by psql with ON_ERROR_STOP.
begin;

-- The 14 crm tables that carry a crm_write policy. writable = direct write grants for authenticated.
-- Deleting a department is for administrators; adding and editing one follows writer_roles (#8579).
create temp table crm_write_tables (table_name text primary key, writable boolean not null, writer_roles text[] not null);
insert into crm_write_tables values
  ('ai_model_config', true, array['administrator']),
  ('department', true, array['administrator','sales','sales_assistant','licensing']),
  ('email_message', true, array['administrator','sales','licensing']),
  ('ignore_rule', true, array['administrator']),
  ('licensor_approval_thread', true, array['administrator','sales','licensing']),
  ('meeting_note', true, array['administrator','sales','licensing']),
  ('note', true, array['administrator','sales','licensing']),
  ('opportunity', true, array['administrator','sales','licensing']),
  ('opportunity_product', true, array['administrator','sales','licensing']),
  ('task', true, array['administrator','sales','licensing']),
  ('contact_ext', true, array['administrator','sales','sales_assistant']),
  ('customer_ext', false, '{}'::text[]),
  ('factory_ext', false, '{}'::text[]),
  ('ingested_domain', false, '{}'::text[]);

-- Catalog checks: the list, the crm_write policies, row security, grants and keys must agree.
do $$
declare v_bad text; v_n int;
begin
  select count(*) into v_n from crm_write_tables;
  if v_n <> 14 then raise exception 'crm_write contracts: expected 14 listed tables, found %', v_n; end if;

  select string_agg(l.table_name, ', ') into v_bad from crm_write_tables l
  where not exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'crm' and c.relname = l.table_name and c.relkind = 'r' and c.relrowsecurity);
  if v_bad is not null then raise exception 'crm_write contracts: not a crm table with row security on: %', v_bad; end if;

  select string_agg(x.name, ', ') into v_bad from (
    (select tablename::text as name from pg_policies where schemaname = 'crm' and policyname = 'crm_write'
     except select table_name from crm_write_tables)
    union all
    (select table_name from crm_write_tables
     except select tablename::text from pg_policies where schemaname = 'crm' and policyname = 'crm_write')) x;
  if v_bad is not null then raise exception 'crm_write contracts: crm_write policies differ from the list: %', v_bad; end if;

  select string_agg(l.table_name, ', ') into v_bad from crm_write_tables l
  where (has_table_privilege('authenticated', format('crm.%I', l.table_name), 'INSERT')::int
       + has_table_privilege('authenticated', format('crm.%I', l.table_name), 'UPDATE')::int
       + has_table_privilege('authenticated', format('crm.%I', l.table_name), 'DELETE')::int)
      <> case when l.writable then 3 else 0 end;
  if v_bad is not null then raise exception 'crm_write contracts: write grants differ from the writable list: %', v_bad; end if;

  select string_agg(l.table_name, ', ') into v_bad from crm_write_tables l
  where not exists (select 1 from pg_index i where i.indrelid = format('crm.%I', l.table_name)::regclass
    and i.indisprimary and array_length(i.indkey::int2[], 1) = 1);
  if v_bad is not null then raise exception 'crm_write contracts: need a single-column primary key: %', v_bad; end if;
end $$;

-- Invented rows: set aside user triggers and foreign/check constraints of the listed tables,
-- and unique keys that count empty values as equal. Undone by the final rollback.
do $$
declare t record; k record;
begin
  for t in select * from crm_write_tables loop
    execute format('alter table crm.%I disable trigger user', t.table_name);
    for k in select conname from pg_constraint where conrelid = format('crm.%I', t.table_name)::regclass
        and contype in ('f', 'c') loop
      execute format('alter table crm.%I drop constraint %I', t.table_name, k.conname);
    end loop;
    for k in select c.conname from pg_constraint c join pg_index i on i.indexrelid = c.conindid
        where c.conrelid = format('crm.%I', t.table_name)::regclass and c.contype = 'u' and i.indnullsnotdistinct loop
      execute format('alter table crm.%I drop constraint %I cascade', t.table_name, k.conname);
    end loop;
  end loop;
end $$;

-- Generic value per column type; used for NOT NULL columns without a default and for the primary key.
create function pg_temp.fixture_literal(p_type oid) returns text language plpgsql as $$
begin
  if p_type = 'uuid'::regtype then return gen_random_uuid()::text;
  elsif (select typcategory from pg_type where oid = p_type) = 'S' then return left(gen_random_uuid()::text, 8);
  elsif p_type = 'bool'::regtype then return 'false';
  elsif p_type = 'int2'::regtype then return (1 + floor(random() * 30000))::int::text;
  elsif p_type in ('int4'::regtype, 'int8'::regtype, 'numeric'::regtype, 'float4'::regtype, 'float8'::regtype) then
    return (900000000 + floor(random() * 90000000))::bigint::text;
  elsif p_type in ('timestamptz'::regtype, 'timestamp'::regtype) then return now()::text;
  elsif p_type = 'date'::regtype then return current_date::text;
  elsif p_type in ('jsonb'::regtype, 'json'::regtype) then return '{}';
  elsif (select typtype from pg_type where oid = p_type) = 'e' then
    return (select enumlabel from pg_enum where enumtypid = p_type order by enumsortorder limit 1);
  elsif (select typcategory from pg_type where oid = p_type) = 'A' then return '{}';
  end if;
  raise exception 'crm_write contracts: no fixture value for type %', format_type(p_type, null);
end $$;

create function pg_temp.fixture_columns(p_tbl regclass, p_pk text) returns text language sql as $$
  select string_agg(format('%I', a.attname), ', ' order by a.attnum) from pg_attribute a
  where a.attrelid = p_tbl and a.attnum > 0 and not a.attisdropped and a.attidentity = '' and a.attgenerated = ''
    and ((a.attnotnull and not a.atthasdef) or a.attname::text = p_pk)
$$;

create function pg_temp.fixture_values(p_tbl regclass, p_pk text) returns text language plpgsql as $$
declare v text;
begin
  select string_agg(format('%L::%s', pg_temp.fixture_literal(a.atttypid), format_type(a.atttypid, a.atttypmod)), ', '
           order by a.attnum) into v
  from pg_attribute a
  where a.attrelid = p_tbl and a.attnum > 0 and not a.attisdropped and a.attidentity = '' and a.attgenerated = ''
    and ((a.attnotnull and not a.atthasdef) or a.attname::text = p_pk);
  return v;
end $$;

-- One fixture row per listed table, inserted as the owner of the tables.
create temp table crm_write_fixture (table_name text primary key, pk_col text not null,
  pk_value text not null, second_insert text not null);

do $$
declare t record; v_tbl regclass; v_pk text; v_cols text; v_pkval text;
begin
  for t in select * from crm_write_tables loop
    v_tbl := format('crm.%I', t.table_name)::regclass;
    select a.attname::text into strict v_pk from pg_index i
      join pg_attribute a on a.attrelid = i.indrelid and a.attnum = i.indkey[0]
      where i.indrelid = v_tbl and i.indisprimary;
    v_cols := pg_temp.fixture_columns(v_tbl, v_pk);
    execute format('insert into %s (%s) values (%s) returning %I::text', v_tbl, v_cols,
      pg_temp.fixture_values(v_tbl, v_pk), v_pk) into v_pkval;
    insert into crm_write_fixture values (t.table_name, v_pk, v_pkval,
      format('insert into %s (%s) values (%s)', v_tbl, v_cols, pg_temp.fixture_values(v_tbl, v_pk)));
  end loop;
end $$;

-- People: real sign-in accounts with an active profile. Roles are stored rows, not token claims.
create temp table crm_write_people (persona text primary key, role_slug text not null, crm_access text not null,
  sub uuid not null default gen_random_uuid(), profile_id uuid not null default gen_random_uuid());
insert into crm_write_people (persona, role_slug, crm_access) values
  ('case A', 'sales', 'revoked'),
  ('case B', 'licensing', 'none'),
  ('case C', 'sales', 'live'),
  ('case D', 'licensing', 'live'),
  ('case E', 'viewer', 'live'),
  ('case F', 'administrator', 'none'),
  ('case G', 'sales_assistant', 'live'),
  ('case H', 'sales_assistant', 'revoked');

-- Account rows are written without the sign-up hook, as in the CRM access contract.
set local session_replication_role = replica;
insert into auth.users (id, email)
  select sub, 'crm-write-' || replace(lower(persona), ' ', '-') || '@example.invalid' from crm_write_people;
set local session_replication_role = origin;
insert into app.profile (id, auth_user_id, email, display_name, status)
  select profile_id, sub, 'crm-write-' || replace(lower(persona), ' ', '-') || '@example.invalid', persona,
         'active'::app.entity_status
  from crm_write_people;
insert into app.role (slug, name)
  select distinct role_slug::app.app_role, role_slug from crm_write_people
  on conflict (slug) do nothing;
insert into app.user_role (profile_id, role_id)
  select p.profile_id, r.id from crm_write_people p join app.role r on r.slug = p.role_slug::app.app_role;
insert into app.app_access (profile_id, app, revoked_at)
  select p.profile_id, 'crm'::app.app_name, case when p.crm_access = 'revoked' then now() end
  from crm_write_people p where p.crm_access in ('live', 'revoked');

-- Runs one statement as one person and always undoes it. Returns ok:<rows>, 42501, or err:<state>:<message>.
create function pg_temp.attempt(p_sub uuid, p_sql text, p_read boolean) returns text language plpgsql as $$
declare v_n bigint;
begin
  perform set_config('request.jwt.claims', jsonb_build_object('sub', p_sub, 'role', 'authenticated',
    'app_metadata', '{}'::jsonb)::text, true);
  perform set_config('request.jwt.claim.sub', p_sub::text, true);
  set local role authenticated;
  if p_read then execute p_sql into v_n;
  else execute p_sql; get diagnostics v_n = row_count; end if;
  raise exception using errcode = 'ZZ816', message = v_n::text;
exception
  when sqlstate 'ZZ816' then return 'ok:' || sqlerrm;
  when insufficient_privilege then return '42501';
  when others then return 'err:' || sqlstate || ':' || sqlerrm;
end $$;

-- Every probe: read for each person and table; insert, update and delete for writable tables.
create temp table crm_write_results (persona text, table_name text, action text, outcome text);

do $$
declare p record; t record; f record; v_action text; v_sql text; v_got text; v_want text;
  v_can_read boolean; v_can_write boolean; v_n int; v_bad text := '';
begin
  for p in select * from crm_write_people order by persona loop
    v_can_read := p.crm_access = 'live' or p.role_slug = 'administrator';
    for t in select * from crm_write_tables order by table_name loop
      select * into strict f from crm_write_fixture where table_name = t.table_name;
      v_can_write := v_can_read and (p.role_slug = 'administrator' or p.role_slug = any (t.writer_roles));
      for v_action in select unnest(case when t.writable then array['read','insert','update','delete']
                                         else array['read'] end) loop
        if v_action = 'read' then
          v_got := pg_temp.attempt(p.sub, format('select count(*) from crm.%I where %I::text = %L',
            t.table_name, f.pk_col, f.pk_value), true);
          v_want := case when v_can_read then 'ok:1' else 'ok:0' end;
        elsif v_action = 'insert' then
          v_got := pg_temp.attempt(p.sub, f.second_insert, false);
          v_want := case when v_can_write then 'ok:1' else '42501' end;
        else
          v_sql := case when v_action = 'update'
            then format('update crm.%I set %I = %I where %I::text = %L', t.table_name, f.pk_col, f.pk_col, f.pk_col, f.pk_value)
            else format('delete from crm.%I where %I::text = %L', t.table_name, f.pk_col, f.pk_value) end;
          v_got := pg_temp.attempt(p.sub, v_sql, false);
          v_want := case when v_can_write and (p.role_slug = 'administrator'
              or (t.table_name, v_action) <> ('department', 'delete')) then 'ok:1' else 'ok:0' end;
        end if;
        insert into crm_write_results values (p.persona, t.table_name, v_action, v_got);
        if v_got is distinct from v_want then
          v_bad := v_bad || format(E'\n%s, %s, %s: expected %s, got %s', p.persona, t.table_name, v_action, v_want, v_got);
        end if;
      end loop;
    end loop;
  end loop;

  -- 8 people x (14 reads + 11 writable tables x 3 writes) = 376 probes.
  select count(*) into v_n from crm_write_results;
  if v_n <> 376 then raise exception 'crm_write contracts: expected 376 probes, ran %', v_n; end if;
  if v_bad <> '' then raise exception 'crm_write contracts: access differs from the CRM access check:%', v_bad; end if;

  -- Every probe was undone: each fixture row is still there for the owner.
  for f in select * from crm_write_fixture loop
    execute format('select count(*)::int from crm.%I where %I::text = %L', f.table_name, f.pk_col, f.pk_value) into v_n;
    if v_n <> 1 then raise exception 'crm_write contracts: fixture row of % was not restored', f.table_name; end if;
  end loop;
end $$;

rollback;
