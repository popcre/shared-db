-- derived-from: none
-- Work issue #8725, claim #8726 (popcre/designflow-backend#1238).
-- An item comment may be up to 500 characters. The application already accepts
-- that, but the live column holds 50, so a longer comment is refused.
-- Test-system half: 20260710172623 (schema dflow).
-- Owner approval (GATEKEEPER Rule 1), Albert Hazan, 2026-12-30 3:24 PM EST:
--   asked "May item comments in live DesignFlow be up to 500 characters long,
--   instead of 50?", choice A "Yes, make both changes", answered "Q218: A"
--
-- app_comment_id becomes uuid, as supabase/tests/dflow_prod_cutover_columns_contract.sql
-- requires. Live has integer; a database built from these migrations already has
-- uuid, so that step runs only where it is still integer, and only while empty.
-- No row, grant, default or index changes.
-- Rollback (forward fix):
--   alter table dflow_prod.comments alter column comment type varchar(50);  -- refused once a longer comment exists
--   alter table dflow_prod.comments alter column app_comment_id type integer using null::integer;

set lock_timeout = '5s';
set statement_timeout = '60s';

alter table dflow_prod.comments alter column comment type character varying(500);

do $$
begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'dflow_prod' and table_name = 'comments'
      and column_name = 'app_comment_id' and data_type = 'integer'
  ) then
    if exists (select 1 from dflow_prod.comments where app_comment_id is not null) then
      raise exception '#8725: dflow_prod.comments.app_comment_id holds values; it was empty on 2026-12-30'
        using errcode = 'feature_not_supported';
    end if;
    alter table dflow_prod.comments alter column app_comment_id type uuid using null::uuid;
  end if;
end $$;
