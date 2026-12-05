-- Contract for migrations 20261225160500 and 20261225163200 (#7422, #7424): oracle_directory_reader has
-- SELECT and exactly one SELECT-only policy on each of the three DesignFlow
-- design and licensing tables. Tables absent on this target are skipped.

do $contract$
declare
  v_rel text;
  v_n int;
begin
  if not exists (select 1 from pg_roles where rolname = 'oracle_directory_reader') then
    raise exception 'oracle_directory_reader is missing';
  end if;
  foreach v_rel in array array[
    'plm.item',
    'plm.designflow_item',
    'plm.licensing_feedback'
  ] loop
    if to_regclass(v_rel) is null then
      raise notice '% absent on this target; skipped', v_rel;
      continue;
    end if;
    if not has_table_privilege('oracle_directory_reader', v_rel, 'SELECT') then
      raise exception 'oracle_directory_reader lacks SELECT on %', v_rel;
    end if;
    if has_table_privilege('oracle_directory_reader', v_rel, 'INSERT,UPDATE,DELETE') then
      raise exception 'oracle_directory_reader can write %', v_rel;
    end if;
    select count(*) filter (where p.policyname = 'oracle_directory_reader_read'
                                and p.cmd = 'SELECT'
                                and p.permissive = 'PERMISSIVE'
                                and p.qual = 'true'
                                and p.roles = array['oracle_directory_reader']::name[])
      into v_n
      from pg_policies p
     where p.schemaname = 'plm'
       and to_regclass(quote_ident(p.schemaname) || '.' || quote_ident(p.tablename)) = to_regclass(v_rel)
       and 'oracle_directory_reader' = any(p.roles)
    having count(*) = 1;
    if v_n is distinct from 1 then
      raise exception 'expected one SELECT policy for oracle_directory_reader on %, found %', v_rel, v_n;
    end if;
  end loop;
  if to_regclass('plm."licensingMilestone"') is not null then
    if has_any_column_privilege('oracle_directory_reader', 'plm."licensingMilestone"', 'SELECT')
       or exists (select 1 from pg_policies
                   where schemaname = 'plm' and tablename = 'licensingMilestone'
                     and 'oracle_directory_reader' = any(roles)) then
      raise exception 'oracle_directory_reader still has access or a policy on the stale milestone snapshot';
    end if;
  end if;
end
$contract$;
