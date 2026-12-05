-- #7424: undo the stale snapshot access from 20261225160500.
-- The live plm.licensing_status read is covered by the order history grants.
-- derived-from: none
begin;
set local lock_timeout = '5s';
set local statement_timeout = '30s';

do $$
begin
  if to_regrole('oracle_directory_reader') is not null
     and to_regclass('plm."licensingMilestone"') is not null then
    drop policy if exists oracle_directory_reader_read on plm."licensingMilestone";
    revoke select on plm."licensingMilestone" from oracle_directory_reader;
  end if;
end $$;

commit;
