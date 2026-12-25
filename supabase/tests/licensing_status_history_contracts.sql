-- Contract tests for popcre/shared-db#8412: plm.licensing_status_history records every status
-- change on core.licensor and core.property, never stops a save, and stays closed.
-- Everything is rolled back; nothing persists.

begin;

do $t$
declare
  v_property uuid;
  v_licensor uuid;
  v_before   bigint;
  v_row      plm.licensing_status_history%rowtype;
  v_bad      text;
  v_role     text;
begin
  -- the temporary watch it replaced is gone, with its triggers
  if to_regnamespace('temp_status_watch') is not null
     or exists (select 1 from pg_trigger where tgrelid in ('core.licensor'::regclass, 'core.property'::regclass)
                 and tgname ~ '_status_(change|truncate)_log') then
    raise exception 'temp_status_watch was left behind';
  end if;

  -- closed to every application role, including by column
  foreach v_role in array array['anon', 'authenticated', 'service_role'] loop
    if has_any_column_privilege(v_role, 'plm.licensing_status_history', 'SELECT, INSERT, UPDATE')
       or has_table_privilege(v_role, 'plm.licensing_status_history', 'DELETE, TRUNCATE')
       or has_function_privilege(v_role, 'plm.record_licensing_status_history()', 'EXECUTE') then
      raise exception 'the status history is open to %', v_role;
    end if;
  end loop;
  if not (select relrowsecurity from pg_class where oid = 'plm.licensing_status_history'::regclass) then
    raise exception 'row security is off on the status history';
  end if;
  if exists (select 1 from pg_roles where rolname = 'ai_readonly_reader')
     and (has_column_privilege('ai_readonly_reader', 'plm.licensing_status_history', 'source_user_id', 'SELECT')
       or has_column_privilege('ai_readonly_reader', 'plm.licensing_status_history', 'source_statement', 'SELECT')) then
    raise exception 'the checking login can read sign-in ids or statements';
  end if;

  -- all six recording triggers fire in every mode
  select string_agg(c || '.' || t, ', ') into v_bad
    from unnest(array['core.licensor', 'core.property']) c
    cross join unnest(array['status_history_row', 'status_history_update', 'status_history_truncate']) t
   where not exists (select 1 from pg_trigger
                      where tgrelid = c::regclass and tgname = t and tgenabled = 'A'
                        and tgfoid = 'plm.record_licensing_status_history()'::regprocedure);
  if v_bad is not null then
    raise exception 'recording triggers missing or not ALWAYS: %', v_bad;
  end if;

  if (select count(*) from pg_trigger
       where tgrelid = 'plm.licensing_status_history'::regclass and tgenabled = 'A'
         and tgname in ('append_only_row', 'append_only_truncate')) <> 2 then
    raise exception 'the append-only guards are missing or not ALWAYS';
  end if;

  -- Set the licensing write guards aside for the rows below; the rollback restores them.
  -- coldlion_core_property_sync_contracts.sql proves the recording through a real guarded sync.
  for v_role in
    select format('alter table %s disable trigger %I', tgrelid::regclass, tgname) from pg_trigger
     where tgrelid in ('core.licensor'::regclass, 'core.property'::regclass)
       and tgname in ('licensor_00_mg05_only_guard', 'licensor_licensing_write_guard', 'property_licensing_write_guard')
  loop
    execute v_role;
  end loop;

  insert into core.licensor (name, code, status)
  values ('ZZ History 8412', 'ZZ8412', 'active') returning id into v_licensor;
  insert into core.property (licensor_id, name, code, status)
  values (v_licensor, 'ZZ History 8412', 'ZZ8412', 'potential') returning id into v_property;
  update core.property set status = 'inactive' where id = v_property;
  select * into v_row from plm.licensing_status_history
   where entity_id = v_property order by id desc limit 1;
  if (v_row.entity_kind, v_row.change_kind, v_row.old_status, v_row.new_status, v_row.entity_code)
       is distinct from ('property', 'update', 'potential', 'inactive', 'ZZ8412')
     or v_row.changed_at is distinct from now() or v_row.source is null then
    raise exception 'a property status change was not recorded correctly: %', v_row;
  end if;

  update core.licensor set status = 'inactive' where id = v_licensor;
  select * into v_row from plm.licensing_status_history
   where entity_id = v_licensor order by id desc limit 1;
  if (v_row.entity_kind, v_row.change_kind, v_row.old_status, v_row.new_status)
       is distinct from ('licensor', 'update', 'active', 'inactive') then
    raise exception 'a licensor status change was not recorded correctly: %', v_row;
  end if;

  -- a save that changes no status records nothing
  select count(*) into v_before from plm.licensing_status_history;
  update core.property set status = status, name = 'ZZ History 8412 renamed' where id = v_property;
  if (select count(*) from plm.licensing_status_history) <> v_before then
    raise exception 'a save that changed no status was recorded';
  end if;

  -- append-only, even for the owner
  begin
    update plm.licensing_status_history set new_status = 'active' where entity_id = v_property;
    raise exception 'history update was allowed';
  exception when restrict_violation then null;
  end;
  begin
    delete from plm.licensing_status_history where entity_id = v_property;
    raise exception 'history delete was allowed';
  exception when restrict_violation then null;
  end;
  begin
    truncate plm.licensing_status_history;
    raise exception 'history truncate was allowed';
  exception when restrict_violation then null;
  end;

  -- a delete is recorded with its last status
  delete from core.property where id = v_property;
  if not exists (select 1 from plm.licensing_status_history
                  where entity_id = v_property and change_kind = 'delete'
                    and old_status = 'inactive' and new_status is null) then
    raise exception 'a deleted property was not recorded';
  end if;

  -- a history that cannot be written never stops the save
  alter table plm.licensing_status_history add constraint zz_refuse_8412 check (false) not valid;
  update core.licensor set status = 'active' where id = v_licensor;
  if (select status::text from core.licensor where id = v_licensor) <> 'active' then
    raise exception 'a failed history write stopped the status save';
  end if;
  raise notice 'status history contracts passed';
end
$t$;

rollback;
