-- u2giants/popdam3#2107: the list of requests to the PopDAM agents.
-- The test names are the "Adversarial cases" of that issue's plan. The case with
-- two real sessions is agent_requests_two_claimers.sh.
--
-- Runs against a THROWAWAY local Supabase stack inside `begin; ... rollback;`
-- (.github/workflows/database-contract-tests.yml). Every value is invented.

do $$
declare
  v_bridge  uuid := gen_random_uuid();
  v_bridge2 uuid := gen_random_uuid();
  v_windows uuid := gen_random_uuid();
  v_a uuid; v_b uuid; v_got uuid; v_created boolean; v_n integer; v_text text;
  v_row public.agent_requests%rowtype;
  v_fn regprocedure; v_role text; v_table regclass; v_priv text;
begin
  insert into public.agent_registrations (id, agent_name, agent_type, agent_key_hash) values
    (v_bridge,  'zztest-ar-bridge',  'bridge',         'zztest-ar-1'),
    (v_bridge2, 'zztest-ar-bridge2', 'bridge',         'zztest-ar-2'),
    (v_windows, 'zztest-ar-windows', 'windows-render', 'zztest-ar-3');

  -- only the service role can use agent requests
  foreach v_table in array array['public.agent_requests', 'public.agent_request_kinds']::regclass[] loop
    foreach v_priv in array array['select', 'insert', 'update', 'delete', 'truncate'] loop
      foreach v_role in array array['anon', 'authenticated'] loop
        if has_table_privilege(v_role, v_table, v_priv) then
          raise exception 'only the service role can use agent requests: % may % %', v_role, v_priv, v_table;
        end if;
      end loop;
      if has_table_privilege('service_role', v_table, v_priv) <> (v_priv = 'select') then
        raise exception 'the service role must read % and change it only through the functions (%)', v_table, v_priv;
      end if;
    end loop;
    if not (select relrowsecurity from pg_class where oid = v_table) then
      raise exception 'row security is off on %', v_table;
    end if;
  end loop;
  v_n := 0;
  for v_fn in select p.oid::regprocedure from pg_proc p
               where p.pronamespace = 'public'::regnamespace
                 and p.proname in ('enqueue_agent_request', 'claim_agent_requests', 'renew_agent_request',
                                   'finish_agent_request', 'cancel_agent_request') loop
    v_n := v_n + 1;
    if has_function_privilege('anon', v_fn, 'execute') or has_function_privilege('authenticated', v_fn, 'execute')
       or not has_function_privilege('service_role', v_fn, 'execute') then
      raise exception 'only the service role can use agent requests: %', v_fn;
    end if;
    if not (select prosecdef and proconfig = array['search_path=""'] from pg_proc where oid = v_fn) then
      raise exception '% must be security definer with an empty search_path', v_fn;
    end if;
  end loop;
  if v_n <> 5 then raise exception 'expected 5 functions, found %', v_n; end if;

  -- no lease is longer than 10 minutes
  begin
    update public.agent_request_kinds set lease_seconds = 601 where kind = 'SCAN';
    raise exception 'a lease longer than 10 minutes was accepted';
  exception when check_violation then null;
  end;

  -- unknown kind is refused
  begin
    perform public.enqueue_agent_request('ZZTEST_NO_SUCH_KIND');
    raise exception 'unknown kind is refused: it was accepted';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.enqueue_agent_request('SNAPSHOT_RESTORE', '{}', 'windows-render');
    raise exception 'a Windows target was accepted for a bridge-only kind';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.enqueue_agent_request('PATH_TEST', '[]');
    raise exception 'a payload that is not an object was accepted';
  exception when check_violation then null;
  end;

  -- a named agent must exist and be able to take the kind
  begin
    perform public.enqueue_agent_request('SCAN', '{}', null, gen_random_uuid());
    raise exception 'a request for an agent that does not exist was accepted';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.enqueue_agent_request('SCAN', '{}', null, v_windows);
    raise exception 'a bridge-only request for a Windows agent was accepted';
  exception when invalid_parameter_value then null;
  end;
  begin
    perform public.enqueue_agent_request('PDF_TEXT_SAMPLE', '{}', 'bridge', v_windows);
    raise exception 'a request for a bridge that names a Windows agent was accepted';
  exception when invalid_parameter_value then null;
  end;

  -- claim is limited to the agent type
  select e.request_id into v_a from public.enqueue_agent_request('PATH_TEST', '{"n":1}') e;
  if exists (select 1 from public.claim_agent_requests(v_windows, array['PATH_TEST'])) then
    raise exception 'claim is limited to the agent type: a Windows agent took a bridge request';
  end if;
  begin
    perform public.claim_agent_requests(gen_random_uuid(), array['PATH_TEST']);
    raise exception 'an unknown agent could ask for requests';
  exception when invalid_parameter_value then null;
  end;
  -- ... and to the kinds it asks for.
  if exists (select 1 from public.claim_agent_requests(v_bridge, array['DIR_BROWSE'])) then
    raise exception 'an agent got a kind it did not ask for';
  end if;

  -- a second request waits its turn, and neither is replaced
  select e.request_id into v_b from public.enqueue_agent_request('PATH_TEST', '{"n":2}') e;
  select c.request_id into v_got from public.claim_agent_requests(v_bridge, array['PATH_TEST', 'DIR_BROWSE']) c;
  if v_got is distinct from v_a then raise exception 'the oldest request was not handed out first'; end if;
  if exists (select 1 from public.claim_agent_requests(v_bridge, array['PATH_TEST'])) then
    raise exception 'an agent got a second request of a kind while it holds one';
  end if;

  -- finish needs the holding agent
  if public.finish_agent_request(v_a, v_bridge2, 'done', '{}') <> 'refused'
     or public.renew_agent_request(v_a, v_bridge2, '{"stolen":true}')
     or public.finish_agent_request(v_b, v_bridge, 'done', '{}') <> 'refused' then
    raise exception 'finish needs the holding agent';
  end if;
  select * into v_row from public.agent_requests where id = v_a;
  if v_row.status <> 'taken' or v_row.taken_by <> v_bridge or v_row.progress is not null or v_row.result is not null then
    raise exception 'a refused finish or renewal changed the request';
  end if;

  -- progress renews the lease
  update public.agent_requests set lease_ends_at = clock_timestamp() + interval '1 second' where id = v_a;
  if not public.renew_agent_request(v_a, v_bridge, '{"processed":1}') then
    raise exception 'the holder could not report progress';
  end if;
  select * into v_row from public.agent_requests where id = v_a;
  if v_row.progress <> '{"processed":1}'
     or v_row.lease_ends_at not between clock_timestamp() + interval '9 minutes' and clock_timestamp() + interval '10 minutes' then
    raise exception 'progress did not renew the lease to at most 10 minutes';
  end if;

  -- second finish is accepted without a second effect
  if public.finish_agent_request(v_a, v_bridge, 'done', '{"answer":1}') <> 'finished' then
    raise exception 'the holder could not finish';
  end if;
  if public.finish_agent_request(v_a, v_bridge, 'failed', '{"answer":2}', 'late') <> 'already' then
    raise exception 'second finish is accepted without a second effect: it was refused';
  end if;
  select * into v_row from public.agent_requests where id = v_a;
  if v_row.status <> 'done' or v_row.result <> '{"answer":1}' or v_row.error is not null or v_row.finished_at is null then
    raise exception 'second finish is accepted without a second effect: it changed the request';
  end if;
  if public.renew_agent_request(v_a, v_bridge) then raise exception 'a finished request was renewed'; end if;
  begin
    perform public.finish_agent_request(v_b, v_bridge, 'waiting');
    raise exception 'a request could end with an unknown status';
  exception when invalid_parameter_value then null;
  end;

  -- late finish is refused and changes nothing: the agent stopped and another took over
  select c.request_id into v_got from public.claim_agent_requests(v_bridge, array['PATH_TEST']) c;
  if v_got is distinct from v_b then raise exception 'the second request did not follow the first'; end if;
  if exists (select 1 from public.claim_agent_requests(v_bridge2, array['PATH_TEST'])) then
    raise exception 'a held request was offered to another agent before its lease ran out';
  end if;
  update public.agent_requests set lease_ends_at = clock_timestamp() - interval '1 second' where id = v_b;
  select c.request_id, c.tries into v_got, v_n from public.claim_agent_requests(v_bridge2, array['PATH_TEST']) c;
  if v_got is distinct from v_b or v_n <> 2 then raise exception 'an expired request was not offered again'; end if;
  if public.finish_agent_request(v_b, v_bridge, 'done', '{"late":true}') <> 'refused' then
    raise exception 'late finish is refused and changes nothing: it was accepted';
  end if;
  select * into v_row from public.agent_requests where id = v_b;
  if v_row.status <> 'taken' or v_row.taken_by <> v_bridge2 or v_row.result is not null then
    raise exception 'late finish is refused and changes nothing: it changed the request';
  end if;
  -- Late, but nobody else took it: the work counts.
  update public.agent_requests set lease_ends_at = clock_timestamp() - interval '1 second' where id = v_b;
  if public.finish_agent_request(v_b, v_bridge2, 'done', '{}') <> 'finished' then
    raise exception 'finished work was thrown away although nobody else had taken the request';
  end if;

  -- a late message from an earlier try of the same agent changes nothing
  select e.request_id into v_a from public.enqueue_agent_request('PATH_TEST') e;
  perform public.claim_agent_requests(v_bridge, array['PATH_TEST']);
  update public.agent_requests set lease_ends_at = clock_timestamp() - interval '1 second' where id = v_a;
  select c.tries into v_n from public.claim_agent_requests(v_bridge, array['PATH_TEST']) c;
  if v_n is distinct from 2 then raise exception 'the same agent did not get its second try'; end if;
  if public.renew_agent_request(v_a, v_bridge, '{"late":true}', 1)
     or public.finish_agent_request(v_a, v_bridge, 'done', '{"late":true}', null, 1) <> 'refused' then
    raise exception 'a late message from an earlier try was accepted';
  end if;
  select * into v_row from public.agent_requests where id = v_a;
  if v_row.status <> 'taken' or v_row.progress is not null or v_row.result is not null then
    raise exception 'a late message from an earlier try changed the request';
  end if;
  if not public.renew_agent_request(v_a, v_bridge, '{}', 2)
     or public.finish_agent_request(v_a, v_bridge, 'done', '{}', null, 2) <> 'finished'
     or public.finish_agent_request(v_a, v_bridge, 'done', '{}', null, 2) <> 'already' then
    raise exception 'the current try could not renew and finish';
  end if;

  -- request fails after its try limit
  select e.request_id into v_a from public.enqueue_agent_request('DIR_BROWSE') e;
  for v_try in 1..3 loop
    select c.request_id into v_got from public.claim_agent_requests(v_bridge, array['DIR_BROWSE']) c;
    if v_got is distinct from v_a then raise exception 'try % was not offered', v_try; end if;
    update public.agent_requests set lease_ends_at = clock_timestamp() - interval '1 second' where id = v_a;
  end loop;
  -- Any agent that checks in reports it, even one of the other type.
  if exists (select 1 from public.claim_agent_requests(v_windows, array['COMPAT_AUDIT'])) then
    raise exception 'something was handed out that nobody asked for';
  end if;
  select * into v_row from public.agent_requests where id = v_a;
  if v_row.status <> 'failed' or v_row.error is null or v_row.finished_at is null then
    raise exception 'request fails after its try limit: it is % with reason %', v_row.status, v_row.error;
  end if;

  -- a lost restore is never run twice
  select e.request_id into v_a from public.enqueue_agent_request('SNAPSHOT_RESTORE') e;
  perform public.claim_agent_requests(v_bridge, array['SNAPSHOT_RESTORE']);
  update public.agent_requests set lease_ends_at = clock_timestamp() - interval '1 second' where id = v_a;
  if exists (select 1 from public.claim_agent_requests(v_bridge, array['SNAPSHOT_RESTORE'])) then
    raise exception 'a restore was offered twice';
  end if;
  select status into v_text from public.agent_requests where id = v_a;
  if v_text <> 'failed' then raise exception 'a lost restore is % instead of failed', v_text; end if;

  -- a kind with one open request returns it, and a finished or cancelled one holds up nothing
  select e.request_id, e.created into v_a, v_created from public.enqueue_agent_request('SCAN', '{"n":1}') e;
  if not v_created then raise exception 'the first scan was not created'; end if;
  select e.request_id, e.created into v_b, v_created from public.enqueue_agent_request('SCAN', '{"n":2}') e;
  if v_b <> v_a or v_created then raise exception 'a second scan did not return the open one'; end if;
  select payload ->> 'n' into v_text from public.agent_requests where id = v_a;
  if v_text <> '1' then raise exception 'a second scan changed the open one'; end if;
  perform public.claim_agent_requests(v_bridge, array['SCAN']);
  if not public.cancel_agent_request(v_a, 'stopped') or public.cancel_agent_request(v_a) then
    raise exception 'a request must be cancelled once';
  end if;
  if public.finish_agent_request(v_a, v_bridge, 'done') <> 'refused' or public.renew_agent_request(v_a, v_bridge) then
    raise exception 'a cancelled request could still be finished or renewed';
  end if;
  select e.request_id, e.created into v_b, v_created from public.enqueue_agent_request('SCAN') e;
  if not v_created or v_b = v_a then raise exception 'a cancelled scan held up the next one'; end if;
  -- ... nor does one whose agent never came back.
  perform public.claim_agent_requests(v_bridge, array['SCAN']);
  update public.agent_requests set tries = max_tries, lease_ends_at = clock_timestamp() - interval '1 second' where id = v_b;
  select e.created into v_created from public.enqueue_agent_request('SCAN') e;
  if not v_created then raise exception 'a lost scan held up the next one'; end if;

  -- a named agent, and work that now belongs to the other type of agent
  perform public.enqueue_agent_request('SIBLING_SCAN', '{}', null, v_bridge2);
  if exists (select 1 from public.claim_agent_requests(v_bridge, array['SIBLING_SCAN'])) then
    raise exception 'a request for one agent went to another';
  end if;
  if not exists (select 1 from public.claim_agent_requests(v_bridge2, array['SIBLING_SCAN'])) then
    raise exception 'the named agent did not get its request';
  end if;
  select e.request_id into v_a from public.enqueue_agent_request('PDF_TEXT_SAMPLE') e;
  select e.request_id into v_b from public.enqueue_agent_request('PDF_TEXT_SAMPLE', '{}', 'bridge') e;
  select c.request_id into v_got
    from public.claim_agent_requests(v_bridge, array['PDF_TEXT_SAMPLE'], array['PDF_TEXT_SAMPLE']) c;
  if v_got is distinct from v_b then raise exception 'the bridge took a sample that did not name it'; end if;
  select c.request_id into v_got from public.claim_agent_requests(v_windows, array['PDF_TEXT_SAMPLE']) c;
  if v_got is distinct from v_a then raise exception 'the Windows agent did not get the open sample'; end if;
  -- Naming one agent also names its type.
  select e.request_id into v_a from public.enqueue_agent_request('PDF_TEXT_SAMPLE', '{}', null, v_bridge2) e;
  select c.request_id into v_got
    from public.claim_agent_requests(v_bridge2, array['PDF_TEXT_SAMPLE'], array['PDF_TEXT_SAMPLE']) c;
  if v_got is distinct from v_a then raise exception 'the named bridge could not take its sample'; end if;
end $$;

-- The service role can really use it, and a signed-in user cannot read a row.
set local role service_role;
select created from public.enqueue_agent_request('PATH_TEST');
select count(*) > 0 as readable from public.agent_requests;
reset role;
set local role authenticated;
do $$
begin
  perform 1 from public.agent_requests;
  raise exception 'only the service role can use agent requests: a signed-in user read the table';
exception when insufficient_privilege then null;
end $$;
reset role;
