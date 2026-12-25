-- Input for scripts/rls-request-constant-wrap.mjs. Read-only: run as ai_readonly_reader
-- through the pooler, unaligned and tuples only, and save the single JSON value.
begin read only;
select json_agg(row_to_json(rule)) from (
  select n.nspname s, c.relname t, p.polname p, p.polcmd cmd, p.polpermissive perm,
    (select array_agg(case when r = 0 then 'public' else pg_get_userbyid(r) end order by 1) from unnest(p.polroles) r) roles,
    pg_get_expr(p.polqual, p.polrelid) q, pg_get_expr(p.polwithcheck, p.polrelid) w,
    c.relrowsecurity rls, c.reltuples::bigint n
  from pg_policy p join pg_class c on c.oid = p.polrelid join pg_namespace n on n.oid = c.relnamespace
  order by 1, 2, 3) rule;
commit;
