-- u2giants/popdam3#2318: claim_tiff_jobs returns 'test' for a queued_test row
-- and 'process' for a queued_process row.
--
-- Runs against a THROWAWAY local Supabase stack inside `begin; ... rollback;`
-- (.github/workflows/database-contract-tests.yml). Every value is invented.

do $$
declare
  v_fn regprocedure := 'public.claim_tiff_jobs(text,integer,integer)'::regprocedure;
  v_modes jsonb;
  v_n integer;
begin
  -- 1. Still security definer with a pinned search_path and the same callers.
  if not exists (select 1 from pg_proc
                  where oid = v_fn and prosecdef and proconfig = array['search_path=public']) then
    raise exception 'TJ-1: claim_tiff_jobs lost security definer or its search_path';
  end if;
  if has_function_privilege('anon', v_fn, 'execute')
     or not has_function_privilege('authenticated', v_fn, 'execute')
     or not has_function_privilege('service_role', v_fn, 'execute') then
    raise exception 'TJ-1: the callers of claim_tiff_jobs changed';
  end if;

  insert into public.tiff_optimization_queue
    (relative_path, filename, file_size, file_modified_at, status, created_at)
  values
    ('zztesttj/1.tif', '1.tif', 1, now(), 'queued_test',    timestamptz '2000-01-01'),
    ('zztesttj/2.tif', '2.tif', 1, now(), 'queued_process', timestamptz '2000-01-02'),
    ('zztesttj/3.tif', '3.tif', 1, now(), 'queued_test',    timestamptz '2000-01-03'),
    ('zztesttj/4.tif', '4.tif', 1, now(), 'scanned',        timestamptz '2000-01-01');

  -- 2. One job at a time, as the agent asks: the oldest first, as a test.
  select jsonb_object_agg(c.filename, c.mode) into v_modes
    from public.claim_tiff_jobs('zztesttj-agent') c;
  if v_modes is distinct from '{"1.tif": "test"}'::jsonb then
    raise exception 'TJ-2: a queued_test row was not claimed as a test: %', v_modes;
  end if;

  -- 3. A mixed batch: each row keeps its own mode.
  select jsonb_object_agg(c.filename, c.mode) into v_modes
    from public.claim_tiff_jobs('zztesttj-agent', 2) c;
  if v_modes is distinct from '{"2.tif": "process", "3.tif": "test"}'::jsonb then
    raise exception 'TJ-3: a mixed batch came back with the wrong modes: %', v_modes;
  end if;

  -- 4. The claimed rows are marked; a row that was never queued is untouched.
  select count(*) into v_n from public.tiff_optimization_queue
   where relative_path like 'zztesttj/%' and status = 'processing'
     and claimed_by = 'zztesttj-agent' and claimed_at is not null;
  if v_n <> 3 or not exists (select 1 from public.tiff_optimization_queue
                              where relative_path = 'zztesttj/4.tif' and status = 'scanned' and claimed_by is null) then
    raise exception 'TJ-4: the queue rows were not marked as expected (% claimed)', v_n;
  end if;
end $$;
