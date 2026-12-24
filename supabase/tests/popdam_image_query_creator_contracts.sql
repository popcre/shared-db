-- shared-db#8253 / u2giants/popdam3#2035: a picture-search job records who started it.
-- Everything is rolled back.
begin;

do $$
declare
  v_user uuid := gen_random_uuid();
  v_id uuid;
  v_old uuid;
  v_status jsonb;
begin
  v_id := public.image_embed_enqueue_query('\x01'::bytea, v_user);
  v_status := public.image_embed_query_status(v_id);
  if v_status->>'created_by' is distinct from v_user::text or v_status->>'status' is distinct from 'pending' then
    raise exception 'the job does not report its creator: %', v_status;
  end if;

  -- The one-argument form still works for the edge function deployed before this change.
  v_old := public.image_embed_enqueue_query('\x01'::bytea);
  v_status := public.image_embed_query_status(v_old);
  if v_status->>'status' is distinct from 'pending' or not v_status ? 'created_by' or v_status->>'created_by' is not null then
    raise exception 'the one-argument form regressed: %', v_status;
  end if;

  if public.image_embed_query_status(gen_random_uuid()) is not null then
    raise exception 'an unknown job returned a status';
  end if;

  begin
    perform public.image_embed_enqueue_query('\x01'::bytea, null);
    raise exception 'a job without a creator was accepted';
  exception when invalid_parameter_value then
    if sqlerrm <> 'DAM_IMAGE_EMBED_CREATOR_REQUIRED' then raise; end if;
  end;
end $$;

do $$
declare
  v_role text;
begin
  foreach v_role in array array['anon', 'authenticated'] loop
    if has_function_privilege(v_role, 'public.image_embed_enqueue_query(bytea,uuid)', 'EXECUTE')
       or has_function_privilege(v_role, 'public.image_embed_query_status(uuid)', 'EXECUTE') then
      raise exception '% can reach the picture-search job functions', v_role;
    end if;
  end loop;
  if not has_function_privilege('service_role', 'public.image_embed_enqueue_query(bytea,uuid)', 'EXECUTE')
     or not has_function_privilege('service_role', 'public.image_embed_query_status(uuid)', 'EXECUTE') then
    raise exception 'service_role lost the picture-search job functions';
  end if;
end $$;

rollback;
