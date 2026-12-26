-- Contract tests for popcre/shared-db#8166: DesignFlow's change history is append-only.
-- Self-contained begin/rollback; nothing persists.
--
-- A. Catalogue: only the owner may update, delete or truncate the live log, by any route
--    (direct, inherited or column grant), and the frozen copy is out of app.
-- B. Behaviour, as each service login that writes history (only when the session may SET
--    ROLE; otherwise a WARNING says it was not exercised).
-- C. The containment check used before retiring the copy reports missing and changed rows.

begin;

do $a$
declare v_bad text;
begin
  -- A1: audit rows cannot be updated by a service login
  select string_agg(r.rolname, ', ' order by r.rolname) into v_bad
  from pg_roles r
  where not r.rolsuper
    and r.rolname !~ '^pg_'
    and not pg_has_role(r.oid, (select relowner from pg_class where oid = 'dflow_prod."AuditLog"'::regclass), 'USAGE')
    and (has_table_privilege(r.oid, 'dflow_prod."AuditLog"', 'UPDATE, DELETE, TRUNCATE')
         or has_any_column_privilege(r.oid, 'dflow_prod."AuditLog"', 'UPDATE'));
  if v_bad is not null then
    raise exception 'A1 audit rows cannot be updated by a service login: % can change dflow_prod.AuditLog', v_bad;
  end if;

  -- A3: audit rows can still be inserted
  select string_agg(w, ', ') into v_bad
  from unnest(array['designflow_prod_backend_runtime','designflow_prod_item_master_runtime','designflow_prod_tracking_runtime']) w
  where not has_table_privilege(w, 'dflow_prod."AuditLog"', 'INSERT');
  if v_bad is not null then
    raise exception 'A3 audit rows can still be inserted: % cannot', v_bad;
  end if;

  if to_regclass('app."AuditLog"') is not null then
    raise exception 'A2 the frozen audit copy is still in app';
  end if;
end
$a$;

do $b$
declare v_role text; v_verb text; v_msg text;
begin
  foreach v_role in array array['designflow_prod_backend_runtime','designflow_prod_item_master_runtime','designflow_prod_tracking_runtime'] loop
    begin
      -- The creator of a role administers it but may not become it until granted; undone by the rollback.
      if not pg_has_role(current_user, v_role, 'SET') then
        execute format('grant %I to %I with inherit false, set true', v_role, current_user);
      end if;
      execute format('set local role %I', v_role);
    exception when insufficient_privilege then
      raise warning 'B NOT EXERCISED: % cannot SET ROLE %', current_user, v_role;
      continue;
    end;

    -- B1: audit rows can still be inserted
    insert into dflow_prod."AuditLog" (user_id_fk, ref_id_fk, "actionType", "oldValue", "newValue", "moduleName", "actionDate")
      values (null, -8166, 'Update', '{}', '{}', 'zz8166', now());

    -- B2: audit rows cannot be updated by a service login
    foreach v_verb in array array[
      'update dflow_prod."AuditLog" set "newValue" = ''x''',
      'delete from dflow_prod."AuditLog"',
      'truncate dflow_prod."AuditLog"'
    ] loop
      begin
        execute v_verb;
        raise exception 'B2 % was not refused for %', v_verb, v_role;
      exception when insufficient_privilege then
        get stacked diagnostics v_msg = message_text;
        if v_msg not like 'permission denied for table AuditLog%' then
          raise exception 'B2 refused for the wrong reason (%): %', v_role, v_msg;
        end if;
      end;
    end loop;
    reset role;
  end loop;
end
$b$;

-- C1: containment check reports unmatched rows
create temp table zz_live (id int, "oldValue" text, "newValue" text, "actionDate" timestamp) on commit drop;
create temp table zz_copy (like zz_live) on commit drop;
insert into zz_live values (1, null, 'a', '2026-01-01'), (2, 'b', 'c', null), (4, 'e', 'CHANGED', null);
insert into zz_copy values (1, null, 'a', '2026-01-01'), (2, 'b', 'c', null), (3, 'd', 'd', null), (4, 'e', 'e', null);

do $c$
declare v_missing int; v_differ int;
begin
  select count(*) filter (where d.id is null),
         count(*) filter (where d.id is not null
           and (a."oldValue", a."newValue", a."actionDate") is distinct from (d."oldValue", d."newValue", d."actionDate"))
    into v_missing, v_differ
  from zz_copy a left join zz_live d on d.id = a.id;
  if (v_missing, v_differ) is distinct from (1, 1) then
    raise exception 'C1 containment check reports unmatched rows: expected 1 missing and 1 different, found % and %', v_missing, v_differ;
  end if;
end
$c$;

rollback;
