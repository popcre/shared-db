-- Issue #8165: a data rule added NOT VALID must be checked soon after.
--
-- NOT VALID is a sound first step: it avoids a long lock. The second step, VALIDATE
-- CONSTRAINT, was never scheduled for ten rules, and three of them were broken.
--
-- What fails this file:   the ten rules of #8165 losing their verified state, an undated
--                         taxonomy source row, or the detector below missing a fixture.
-- What only warns:        any other rule left NOT VALID for more than 14 days. The age
--                         comes from the latest migration that adds the rule, or the
--                         first to name it when the add is built dynamically. A later
--                         unrelated mention does not reset it (#8377). A rule no
--                         recorded migration names is reported too.
-- Not looked at:          schemas Supabase manages, and the retired DesignFlow copy
--                         (dflow), which production no longer has.
--
-- To clear a warning: count the rows that break the rule, repair them, then add a
-- migration with ALTER TABLE ... VALIDATE CONSTRAINT.

begin;

create function pg_temp.unvalidated_constraints(p_older_than interval)
returns table (rule text, added_on timestamptz)
language plpgsql as $f$
declare
  r record;
  v_added timestamptz;
begin
  for r in
    select n.nspname, t.relname, c.conname
      from pg_constraint c
      join pg_class t on t.oid = c.conrelid
      join pg_namespace n on n.oid = t.relnamespace
     where not c.convalidated
       and n.nspname not in ('dflow', 'auth', 'storage', 'realtime', 'vault', 'extensions',
                             'cron', 'net', 'graphql', 'pgmq', 'supabase_functions')
       and n.nspname !~ '^pg_(catalog|toast)'
     order by 1, 2, 3
  loop
    v_added := null;
    if exists (select 1 from information_schema.columns
                where table_schema = 'supabase_migrations'
                  and table_name = 'schema_migrations' and column_name = 'statements') then
      execute $q$
        select to_timestamp(coalesce(max(m.version) filter (where s.sql ~* $2 and s.sql ~* $3),
                                     min(m.version)), 'YYYYMMDDHH24MISS')
          from supabase_migrations.schema_migrations m
         cross join lateral unnest(m.statements) x(raw)
         cross join lateral (select regexp_replace(x.raw, '--[^\n]*|"', '', 'g')) s(sql)
         where m.version ~ '^[0-9]{14}$'
           and position($1 in s.sql) > 0 $q$
        into v_added
       using r.conname,
             'add\s+constraint\s+' || regexp_replace(r.conname, '(\W)', '\\\1', 'g') || '\M',
             '\m' || r.nspname || '\.' || r.relname || '\M';
    end if;
    if v_added is null or v_added < now() - p_older_than then
      rule := format('%I.%I: %I', r.nspname, r.relname, r.conname);
      added_on := v_added;
      return next;
    end if;
  end loop;
end
$f$;

-- The detector itself: it must see an unverified rule and stop seeing it once verified.
create table public.zz_fixture_8165 (n int);
insert into public.zz_fixture_8165 values (-1);
alter table public.zz_fixture_8165 add constraint zz_fixture_8165_positive check (n > 0) not valid;
do $detector$
begin
  if not exists (select 1 from pg_temp.unvalidated_constraints('14 days')
                  where rule = 'public.zz_fixture_8165: zz_fixture_8165_positive') then
    raise exception '#8165: the detector missed an unverified rule';
  end if;
end
$detector$;

-- Its age is the migration that added it: a later migration that only names it, even in
-- a comment about adding it, or adds the same name to another schema's copy of the table,
-- must not postpone the warning; adding it again does.
create schema if not exists supabase_migrations;
create table if not exists supabase_migrations.schema_migrations (version text primary key);
alter table supabase_migrations.schema_migrations add column if not exists statements text[];
insert into supabase_migrations.schema_migrations (version, statements) values
  ('19990101000000', array['alter table public.zz_fixture_8165 add constraint zz_fixture_8165_positive check (n > 0) not valid']),
  ('29991231000000', array[E'-- add constraint zz_fixture_8165_positive\ncomment on table public.zz_fixture_8165 is $$see zz_fixture_8165_positive$$',
                           'alter table zz_other.zz_fixture_8165 add constraint zz_fixture_8165_positive check (n > 0) not valid']);
do $detector$
begin
  if not exists (select 1 from pg_temp.unvalidated_constraints('14 days')
                  where rule = 'public.zz_fixture_8165: zz_fixture_8165_positive'
                    and extract(year from added_on) = 1999) then
    raise exception '#8377: an unrelated later migration postponed the warning';
  end if;
  update supabase_migrations.schema_migrations set statements = (
    select statements from supabase_migrations.schema_migrations where version = '19990101000000')
   where version = '29991231000000';
  if exists (select 1 from pg_temp.unvalidated_constraints('14 days')
              where rule like 'public.zz_fixture_8165:%') then
    raise exception '#8377: a rule added again recently is reported as old';
  end if;
  delete from supabase_migrations.schema_migrations where version in ('19990101000000', '29991231000000');
  update public.zz_fixture_8165 set n = 1;
end
$detector$;
alter table public.zz_fixture_8165 validate constraint zz_fixture_8165_positive;
do $detector$
begin
  if exists (select 1 from pg_temp.unvalidated_constraints('14 days')
              where rule like 'public.zz_fixture_8165:%') then
    raise exception '#8165: the detector still reports a verified rule';
  end if;
end
$detector$;

-- no constraint remains unvalidated (the ten rules of #8165)
do $ten$
declare
  v_bad text;
begin
  select string_agg(x.tbl || ': ' || x.con, ', ') into v_bad
    from (values
      ('dam.asset', 'dam_asset_seen_order'),
      ('dam.asset', 'dam_asset_missing_after_first_seen'),
      ('core.taxonomy_source_ref', 'taxonomy_source_ref_seen_order'),
      ('core.taxonomy_source_ref', 'taxonomy_source_ref_missing_after_first_seen'),
      ('core.taxonomy_source_ref', 'taxonomy_source_ref_first_seen_present'),
      ('core.taxonomy_source_ref', 'taxonomy_source_ref_last_seen_present'),
      ('plm.wb_capture', 'wb_capture_target_chk'),
      ('app.user_notification', 'user_notification_workflow_action_id_fkey'),
      ('dflow_prod.sample_box', 'sample_box_owner_factory_fkey'),
      ('plm.art_piece_attachment', 'art_piece_attachment_art_piece_id_fkey')
    ) x(tbl, con)
   where not exists (select 1 from pg_constraint c
                      where c.conrelid = to_regclass(x.tbl) and c.conname = x.con and c.convalidated)
     -- A database rebuilt from migrations alone never had the art piece key.
     and not (x.con = 'art_piece_attachment_art_piece_id_fkey'
              and not exists (select 1 from pg_constraint c
                               where c.conrelid = to_regclass(x.tbl) and c.conname = x.con));
  if v_bad is not null then
    raise exception 'no constraint remains unvalidated FAILED: missing or unverified: %', v_bad;
  end if;
end
$ten$;

-- every taxonomy source row has first and last seen dates
do $dates$
begin
  if exists (select 1 from core.taxonomy_source_ref where first_seen_at is null or last_seen_at is null) then
    raise exception 'every taxonomy source row has first and last seen dates FAILED';
  end if;
end
$dates$;

-- date repair archived all original rows: each kept row held an empty date, names its
-- evidence, never moves before the row was recorded, and still exists; and only owners
-- and the read-only reader can see the copies.
do $archive$
begin
  if exists (select 1 from archive.taxonomy_source_ref_dates_8165 a
              left join core.taxonomy_source_ref r on r.id = a.id
             where r.id is null
                or (a.first_seen_at is not null and a.last_seen_at is not null)
                or a.new_first_seen_at is null
                or a.new_last_seen_at is null
                or a.new_last_seen_at < a.new_first_seen_at
                or a.last_seen_basis is null) then
    raise exception 'date repair archived all original rows FAILED';
  end if;
  if exists (select 1
               from unnest(array['anon', 'authenticated', 'service_role']) g(role),
                    unnest(array['archive.taxonomy_source_ref_dates_8165',
                                 'archive.art_piece_attachment_relink_8165']) t(tbl)
              where has_table_privilege(g.role, t.tbl, 'select')) then
    raise exception 'the saved copies of #8165 are readable by an application role';
  end if;
end
$archive$;

-- no attachment points to a missing art piece
do $orphans$
declare
  v_parent regclass;
  v_count bigint;
begin
  select confrelid into v_parent from pg_constraint
   where conrelid = 'plm.art_piece_attachment'::regclass
     and conname = 'art_piece_attachment_art_piece_id_fkey';
  if v_parent is null then return; end if;  -- see above
  execute format('select count(*) from plm.art_piece_attachment a
                   where not exists (select 1 from %s p where p.id = a.art_piece_id)', v_parent)
    into v_count;
  if v_count > 0 then
    raise exception 'no attachment points to a missing art piece FAILED: % row(s)', v_count;
  end if;
end
$orphans$;

-- Advisory: list anything else that has waited too long.
do $advisory$
declare
  r record;
begin
  for r in select * from pg_temp.unvalidated_constraints('14 days') loop
    raise warning 'UNVERIFIED RULE older than 14 days (added %): % -- see #8165',
      coalesce(r.added_on::date::text, 'date unknown'), r.rule;
  end loop;
end
$advisory$;

rollback;
