-- #7503: Each catalog snapshot replaces the previous endpoint prices.
-- derived-from: 20261225163002
begin;
create or replace function core.record_ai_provider_prices(
  p_model_id text,
  p_prices jsonb,
  p_checked_at timestamptz default null
) returns integer
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_model text := trim(coalesce(p_model_id, ''));
  v_at timestamptz := coalesce(p_checked_at, now());
  v_count integer;
begin
  if v_model = '' then
    raise exception 'core: model_id must not be blank'
      using errcode = 'invalid_parameter_value';
  end if;
  if p_prices is null or jsonb_typeof(p_prices) <> 'object' then
    raise exception 'core: prices must be a JSON object keyed by endpoint tag'
      using errcode = 'invalid_parameter_value';
  end if;
  if v_at > now() + interval '5 minutes' then
    raise exception 'core: checked_at must not be in the future'
      using errcode = 'invalid_parameter_value';
  end if;

  update core.ai_provider_registry r
     set price_prompt = case when jsonb_typeof(p_prices -> r.provider_slug -> 'prompt') in ('number', 'string')
                                 then nullif(p_prices -> r.provider_slug ->> 'prompt', '')::numeric end,
         price_completion = case when jsonb_typeof(p_prices -> r.provider_slug -> 'completion') in ('number', 'string')
                                 then nullif(p_prices -> r.provider_slug ->> 'completion', '')::numeric end,
         price_checked_at = v_at
   where r.model_id = v_model;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;

commit;
