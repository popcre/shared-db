-- Contract for migration 20261225172445 (#7658): oracle_directory_reader has
-- SELECT and no write on the two DesignFlow RFQ tables, and no policy: row
-- security is off there, so 20261226233948 removed them (#8171). Tables absent
-- on this target are skipped.

do $contract$
declare
  v_rel text;
begin
  if not exists (select 1 from pg_roles where rolname = 'oracle_directory_reader') then
    raise exception 'oracle_directory_reader is missing';
  end if;
  foreach v_rel in array array['plm."RFQItem"', 'plm."RFQVendor"'] loop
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
    if exists (select 1 from pg_policy where polrelid = to_regclass(v_rel)) then
      raise exception '% has row security off, so it must carry no policy', v_rel;
    end if;
  end loop;
end
$contract$;
