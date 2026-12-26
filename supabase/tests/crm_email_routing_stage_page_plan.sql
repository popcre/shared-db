-- Contracts for 20261226164909_crm_email_routing_stage_page_indexes.sql (popcre/shared-db#8236).
-- Every Email Routing tab must return the same emails in the same order as a plain reference
-- query, without reading the whole table, on every call of a connection and not just the first.
--
-- The plan is judged by what the real function does: Postgres counts table scans, index scans and
-- rows fetched per transaction, and those counters are compared before and after each call.
-- Fixtures roll back.
begin;

-- Rows read from crm.email_message so far in this transaction, by any route.
create function pg_temp.email_rows_read() returns bigint language sql volatile as $$
  select pg_stat_get_xact_tuples_returned('crm.email_message'::regclass)
       + pg_stat_get_xact_tuples_fetched('crm.email_message'::regclass)
       + (select coalesce(sum(pg_stat_get_xact_tuples_fetched(i.indexrelid)), 0)::bigint
            from pg_index i where i.indrelid = 'crm.email_message'::regclass);
$$;

do $contracts$
declare
  v_allowed uuid; v_allowed_auth uuid;
  v_denied uuid; v_denied_auth uuid;
  v_customer uuid; v_department uuid; v_opportunity uuid;
  v_tag text := 'ZZTEST-8236 ' || gen_random_uuid()::text;
  v_stages constant text[] := array['all', 'needs_program', 'skipped', 'needs_department', 'routed', 'needs_company'];
  v_stage text;
  v_index text;
  v_total bigint; v_in_stage bigint;
  v_ids uuid[]; v_expected uuid[]; v_paged uuid[];
  v_scans bigint; v_rows bigint; v_uses bigint;
  v_ok boolean;
begin
  select p.id, p.auth_user_id into v_allowed, v_allowed_auth
    from app.profile p where p.status = 'active' and p.auth_user_id is not null
   order by p.created_at, p.id limit 1 offset 0;
  select p.id, p.auth_user_id into v_denied, v_denied_auth
    from app.profile p where p.status = 'active' and p.auth_user_id is not null
   order by p.created_at, p.id limit 1 offset 1;
  if v_denied is null then
    raise exception 'fixture requires two active authenticated profiles';
  end if;
  delete from app.user_role where profile_id in (v_allowed, v_denied);
  delete from app.app_access where profile_id in (v_allowed, v_denied) and app = 'crm';
  insert into app.app_access (profile_id, app) values (v_allowed, 'crm');

  insert into core.customer (name) values (v_tag) returning id into v_customer;
  insert into crm.department (company_id, name) values (v_customer, v_tag) returning id into v_department;
  insert into crm.opportunity (name) values (v_tag) returning id into v_opportunity;

  -- Three large tabs of 8,000, with previews of a usual length so rows take their usual room.
  -- Ten emails share each date; every 500th has no date.
  insert into crm.email_message
    (external_source, external_id, subject, body_preview, received_at, routing_status, company_id, department_id)
  select 'zztest-8236', v_tag || ' large ' || n, v_tag, repeat('preview ', 100),
         case when n % 500 = 0 then null else timestamptz '2026-01-01' + (n / 10) * interval '1 hour' end,
         case n % 3 when 0 then 'SKIPPED' when 1 then 'COMPANY_ONLY' else 'COMPANY_DEPT' end,
         case when n % 3 <> 0 then v_customer end,
         case when n % 3 = 2 then v_department end
    from generate_series(1, 24000) n;
  -- Two small tabs, 8 and 80, older than nearly everything, so an ordered walk must read it all.
  insert into crm.email_message
    (external_source, external_id, subject, body_preview, received_at, routing_status, company_id, department_id, opportunity_id)
  select 'zztest-8236', v_tag || ' small ' || k || n, v_tag, repeat('preview ', 100),
         case when n % 8 = 0 then null else timestamptz '2025-01-01' + (n / 3) * interval '1 hour' end,
         case when n % 2 = 0 then null else 'UNROUTED' end,
         case k when 'routed' then v_customer end,
         case k when 'routed' then v_department end,
         case k when 'routed' then v_opportunity end
    from unnest(array['needs_company', 'routed']) k,
         generate_series(1, case k when 'routed' then 80 else 8 end) n;
  analyze crm.email_message;

  create temporary table expected_page on commit drop as
  select x.id, s.stage,
         row_number() over (partition by s.stage order by x.received_at desc nulls last, x.id) as rn
    from (select e.id, e.received_at,
                 case when e.opportunity_id is not null then 'routed'
                      when e.routing_status = 'SKIPPED' then 'skipped'
                      when e.company_id is null then 'needs_company'
                      when e.department_id is null then 'needs_department'
                      else 'needs_program' end as own_stage
            from crm.email_message e) x
    cross join lateral (values ('all'), (x.own_stage)) s(stage);
  select count(*) into v_total from expected_page where stage = 'all';

  perform set_config('request.jwt.claim.sub', v_denied_auth::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_denied_auth)::text, true);
  begin
    perform * from api.crm_email_routing_stage_page('all', 10, 0);
    v_ok := false;
  exception when insufficient_privilege then v_ok := true;
  end;
  if not v_ok then raise exception 'FAILED: caller without CRM access is refused'; end if;
  raise notice 'PASSED: caller without CRM access is refused';

  perform set_config('request.jwt.claim.sub', v_allowed_auth::text, true);
  perform set_config('request.jwt.claims', json_build_object('sub', v_allowed_auth)::text, true);
  begin
    perform * from api.crm_email_routing_stage_page('bogus', 10, 0);
    v_ok := false;
  exception when invalid_parameter_value then v_ok := true;
  end;
  if not v_ok then raise exception 'FAILED: unknown stage is refused'; end if;
  raise notice 'PASSED: unknown stage is refused';

  foreach v_stage in array v_stages loop
    v_paged := '{}';
    for v_page in 0..3 loop
      select coalesce(array_agg(p.id order by p.ord), '{}') into v_ids
        from rows from (api.crm_email_routing_stage_page(v_stage, 250, v_page * 250)) with ordinality
             as p(id, c2, c3, c4, c5, c6, c7, c8, c9, c10, c11, c12, c13, c14, c15, c16, c17, c18, ord);
      v_paged := v_paged || v_ids;
    end loop;
    if (select count(distinct u) from unnest(v_paged) u) <> cardinality(v_paged) then
      raise exception 'FAILED: pages do not repeat or skip rows with equal dates: % repeats', v_stage;
    end if;
    select coalesce(array_agg(x.id order by x.rn), '{}') into v_expected
      from expected_page x where x.stage = v_stage and x.rn <= 1000;
    if v_paged is distinct from v_expected then
      raise exception 'FAILED: each stage matches the reference query: % differs', v_stage;
    end if;
  end loop;
  raise notice 'PASSED: each stage matches the reference query';
  raise notice 'PASSED: pages do not repeat or skip rows with equal dates';

  -- Each small tab fits on one page and holds emails with and without a date.
  foreach v_stage in array array['needs_company', 'routed'] loop
    select bool_or(p.received_at is null)
           and max(p.ord) filter (where p.received_at is not null)
             < min(p.ord) filter (where p.received_at is null)
      into v_ok
      from rows from (api.crm_email_routing_stage_page(v_stage, 1000, 0)) with ordinality
           as p(id, c2, c3, c4, received_at, c6, c7, c8, c9, c10, c11, c12, c13, c14, c15, c16, c17, c18, ord);
    if v_ok is not true then
      raise exception 'FAILED: emails without a date sort last: %', v_stage;
    end if;
  end loop;
  raise notice 'PASSED: emails without a date sort last';

  -- Without this setting Postgres may, depending on costs, keep one general plan for every tab.
  if not exists (select from pg_proc p
                  where p.oid = 'api.crm_email_routing_stage_page(text,integer,integer)'::regprocedure
                    and 'plan_cache_mode=force_custom_plan' = any (p.proconfig)) then
    raise exception 'FAILED: repeated calls keep using the right index: the function may reuse a general plan';
  end if;

  -- Six tabs in turn, ten rounds on this one connection. Full needs_program pages come first in
  -- each round: they are the dearest to plan for, so they invite one shared general plan.
  for v_round in 1..10 loop
    perform * from api.crm_email_routing_stage_page('needs_program', 1000, 0);
    foreach v_stage in array v_stages loop
      v_index := case v_stage
        when 'needs_company' then 'crm.crm_email_message_needs_company_page_idx'
        when 'routed' then 'crm.crm_email_message_routed_page_idx'
        else 'crm.crm_email_message_received_nulls_last_id_idx' end;
      if to_regclass(v_index) is null then
        raise exception 'FAILED: repeated calls keep using the right index: % is missing', v_index;
      end if;
      select count(*) into v_in_stage from expected_page where stage = v_stage;
      v_scans := pg_stat_get_xact_numscans('crm.email_message'::regclass);
      v_uses := pg_stat_get_xact_numscans(to_regclass(v_index));
      v_rows := pg_temp.email_rows_read();
      perform * from api.crm_email_routing_stage_page(v_stage, 250, 0);
      if pg_stat_get_xact_numscans('crm.email_message'::regclass) <> v_scans then
        raise exception 'FAILED: no stage reads the whole table: % scanned it in round %', v_stage, v_round;
      end if;
      v_rows := pg_temp.email_rows_read() - v_rows;
      if v_rows > (case when v_in_stage < 250 then v_in_stage else v_total / 4 end) then
        raise exception 'FAILED: no stage reads the whole table: % read % of % rows in round %',
          v_stage, v_rows, v_total, v_round;
      end if;
      -- While few emails are routed, the older opportunity_id index serves that tab equally well.
      if v_stage <> 'routed' and pg_stat_get_xact_numscans(to_regclass(v_index)) = v_uses then
        raise exception 'FAILED: repeated calls keep using the right index: % did not use % in round %',
          v_stage, v_index, v_round;
      end if;
    end loop;
  end loop;
  raise notice 'PASSED: no stage reads the whole table';
  raise notice 'PASSED: repeated calls keep using the right index';
end
$contracts$;

rollback;
