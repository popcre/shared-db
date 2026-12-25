-- Contract tests for popcre/shared-db#8167: hand-made backup tables stay out of the
-- schemas the API exposes, and the archived ones are closed to every application role.
-- Read only; nothing persists.

begin;

do $a$
declare v_bad text;
begin
  -- no backup table remains in an exposed schema
  -- Exposed schemas: pgrst.db_schemas on the authenticator role.
  -- The two documented PopDAM undo tables carry their own retirement note.
  select string_agg(format('%I.%I', n.nspname, c.relname), ', ') into v_bad
  from pg_class c join pg_namespace n on n.oid = c.relnamespace
  where c.relkind in ('r', 'p')
    and n.nspname in ('public', 'graphql_public', 'api', 'crm', 'pim', 'core', 'app')
    and c.relname ~* '(^_?bak_|_bak(_|$)|backup)'
    and format('%I.%I', n.nspname, c.relname) not in
      ('public.asset_designer_sheet_backup', 'public.pdf_text_samples_backup');
  if v_bad is not null then
    raise exception 'no backup table remains in an exposed schema: found %', v_bad;
  end if;

  -- a hand-made backup schema is not left behind
  select string_agg(nspname, ', ') into v_bad from pg_namespace where nspname ~* 'backup';
  if v_bad is not null then
    raise exception 'a backup schema was left behind: %', v_bad;
  end if;

  -- the archived backups are closed to every application role
  select string_agg(format('%s on %s', r.rolname, c.relname), ', ') into v_bad
  from pg_class c
  join pg_namespace n on n.oid = c.relnamespace and n.nspname = 'archive'
  cross join (select rolname from pg_roles
              where rolname in ('anon', 'authenticated', 'service_role')) r
  where c.relname in (
      'ep001_item_header_20261124',
      'ep001_item_detail_20261124',
      'ep001_item_order_links_20261124',
      'ep001_merch_group_20261124',
      'ep001_merch_group_headers_20261124',
      'ep001_season_code_20261124',
      'product_category_before_ruling_20261203',
      'product_category_before_ruling_20261204')
    and has_table_privilege(r.rolname, c.oid, 'SELECT, INSERT, UPDATE, DELETE, TRUNCATE');
  if v_bad is not null then
    raise exception 'archived backups are closed to application roles: %', v_bad;
  end if;
end
$a$;

rollback;
