-- derived-from: none
-- popcre/shared-db#8477: align the crm_write policy on 14 crm tables with the CRM access
-- check. Each table keeps its role list, its grants and its crm_read policy. Each check is
-- a scalar sub-select, so it runs once per query.
-- Tests: supabase/tests/crm_write_policies_contracts.sql.
-- Rollback: a new migration with the previous expressions.

-- Take every table lock together, waiting at most one second at a time so that ordinary
-- reads are never held up for longer than that.
do $lock$
declare v_try int;
begin
  perform set_config('lock_timeout', '1s', true);
  for v_try in 1..20 loop
    begin
      lock table crm.ai_model_config, crm.contact_ext, crm.customer_ext, crm.department, crm.email_message,
        crm.factory_ext, crm.ignore_rule, crm.ingested_domain, crm.licensor_approval_thread,
        crm.meeting_note, crm.note, crm.opportunity, crm.opportunity_product, crm.task
        in access exclusive mode;
      exit;
    exception when lock_not_available or deadlock_detected then
      if v_try = 20 then raise; end if;
      perform pg_sleep(2);
    end;
  end loop;
end $lock$;

-- Stop unless all 14 policies are exactly the ones this file was written against.
do $before$
declare v_same int;
begin
  select count(*) into v_same from pg_policies p
  where p.schemaname = 'crm' and p.policyname = 'crm_write'
    and p.cmd = 'ALL' and p.permissive = 'PERMISSIVE' and p.roles = array['authenticated']::name[]
    and p.with_check = p.qual
    and p.qual = case when p.tablename = 'contact_ext'
      then '(app.has_role(''administrator''::app.app_role) OR app.has_any_role(ARRAY[''sales''::app.app_role]))'
      else '(app.has_role(''administrator''::app.app_role) OR app.has_any_role(ARRAY[''sales''::app.app_role, ''licensing''::app.app_role]))' end;
  if v_same <> 14 or (select count(*) from pg_policies where schemaname = 'crm' and policyname = 'crm_write') <> 14 then
    raise exception '8477: the crm_write policies are not the expected 14; nothing was applied';
  end if;
end $before$;

alter policy crm_write on crm.ai_model_config
  using ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])))
  with check ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])));
alter policy crm_write on crm.contact_ext
  using ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales']::app.app_role[])))
  with check ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales']::app.app_role[])));
alter policy crm_write on crm.customer_ext
  using ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])))
  with check ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])));
alter policy crm_write on crm.department
  using ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])))
  with check ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])));
alter policy crm_write on crm.email_message
  using ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])))
  with check ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])));
alter policy crm_write on crm.factory_ext
  using ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])))
  with check ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])));
alter policy crm_write on crm.ignore_rule
  using ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])))
  with check ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])));
alter policy crm_write on crm.ingested_domain
  using ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])))
  with check ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])));
alter policy crm_write on crm.licensor_approval_thread
  using ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])))
  with check ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])));
alter policy crm_write on crm.meeting_note
  using ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])))
  with check ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])));
alter policy crm_write on crm.note
  using ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])))
  with check ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])));
alter policy crm_write on crm.opportunity
  using ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])))
  with check ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])));
alter policy crm_write on crm.opportunity_product
  using ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])))
  with check ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])));
alter policy crm_write on crm.task
  using ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])))
  with check ((select app.has_app_access('crm'::app.app_name))
    and (select app.has_any_role(array['administrator','sales','licensing']::app.app_role[])));
