-- #8200, migration 20261226181500 (claim #8208).
-- Proves: the unused merch-group master tables and their two functions exist only
-- under their *_retired_20261224 names; the undo (rename back) restores them; the
-- migration refuses, renaming nothing, while another table references them.
-- HOW TO RUN: psql -f against the CI replay database (production-shaped) as the
-- migration owner. One transaction, ends in ROLLBACK.

\set ON_ERROR_STOP 1
\set mig `sed -e '/^begin;$/d' -e '/^commit;$/d' supabase/migrations/20261226181500_retire_merch_group_master_tables.sql`

begin;

create function pg_temp.assert_state(p_retired boolean) returns void language plpgsql as $f$
declare
  live text := case when p_retired then '_retired_20261224' else '' end;
  gone text := case when p_retired then '' else '_retired_20261224' end;
  s text; t text;
begin
  foreach s in array array['core', 'dflow_prod'] loop
    foreach t in array array['merchGroupMaster', 'merchGroupRelations'] loop
      if to_regclass(format('%I.%I', s, t || live)) is null
         or to_regclass(format('%I.%I', s, t || gone)) is not null then
        raise exception 'contract failed: %.% is not in the expected state (retired=%)', s, t, p_retired;
      end if;
    end loop;
  end loop;
  foreach t in array array['get_child_id', 'get_parent_id'] loop
    if (select array_agg(proname::text) from pg_proc
         where pronamespace = 'dflow_prod'::regnamespace and proname like t || '%')
       is distinct from array[t || live] then
      raise exception 'contract failed: function % is not in the expected state (retired=%)', t, p_retired;
    end if;
  end loop;
  if to_regclass('dflow_prod."merchGroup"') is null then
    raise exception 'contract failed: the live merchGroup table is missing';
  end if;
end $f$;

-- A: retired by the replay.
select pg_temp.assert_state(true);

-- B: the undo.
alter table core."merchGroupMaster_retired_20261224" rename to "merchGroupMaster";
alter table core."merchGroupRelations_retired_20261224" rename to "merchGroupRelations";
alter table dflow_prod."merchGroupMaster_retired_20261224" rename to "merchGroupMaster";
alter table dflow_prod."merchGroupRelations_retired_20261224" rename to "merchGroupRelations";
alter function dflow_prod.get_child_id_retired_20261224(character varying, character varying, character varying, character varying, character varying, integer) rename to get_child_id;
alter function dflow_prod.get_parent_id_retired_20261224(character varying, character varying, integer) rename to get_parent_id;
select pg_temp.assert_state(false);
select dflow_prod.get_child_id('x', 'x', 'x', 'x', '02', 1);

-- C: a foreign key from another table stops the migration before any rename.
create table core.zz8200_child (mg_id integer references core."merchGroupMaster" (mg_id));
savepoint before_refusal;
\set ON_ERROR_STOP 0
:mig
\set ON_ERROR_STOP 1
rollback to savepoint before_refusal;
select pg_temp.assert_state(false);
drop table core.zz8200_child;

-- D: with nothing depending on them, it renames them again.
:mig
select pg_temp.assert_state(true);

rollback;
