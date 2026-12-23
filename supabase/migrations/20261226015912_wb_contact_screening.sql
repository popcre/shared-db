-- #7506: the Warner style-guide loader screens contact addresses out of what it
-- stores, so replaying an old capture cannot put a redacted value back.
-- Screening changes a row's fallback identity, so it ships with the redaction
-- in 20261226015913 and never alone.
-- derived-from: 20260830191719

set lock_timeout = '5s';

create or replace function plm.wb_screen_contact(p_text text)
returns text
language sql
immutable
set search_path = pg_catalog
as $$
  select regexp_replace(p_text, '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}', '[contact removed]', 'g')
$$;

revoke all on function plm.wb_screen_contact(text) from public, anon, authenticated;
grant execute on function plm.wb_screen_contact(text) to service_role;

-- Patch the installed loader. source_hash stays the hash of the incoming row,
-- so a replay of the same capture reports nothing inserted or updated.
do $patch$
declare
  v_def text := pg_get_functiondef('plm.sync_wb_normalized_target(uuid,text,jsonb,text,numeric)'::regprocedure);
  v_from integer;
  v_len integer;
  v_seg text;
  v_new text;
  r record;
begin
  -- Duplicate preflight: two identities that screen to the same key are refused, never collapsed.
  v_new := $s$when p_target='wb_style_guide_normalized' then concat_ws('|',value->>'source_namespace',coalesce(nullif(value->>'source_id',''),'fallback:'||plm.wb_screen_contact(value->>'fallback_key')))
   when p_target in('wb_franchise',$s$;
  if position($s$when p_target in('wb_franchise',$s$ in v_def) = 0
     or position($s$'fallback:'||(value->>'style_guide_fallback_key')$s$ in v_def) = 0 then
    raise exception '#7506: installed loader body was not recognized (preflight)';
  end if;
  v_def := replace(v_def, $s$when p_target in('wb_franchise',$s$, v_new);
  v_def := replace(v_def, $s$'fallback:'||(value->>'style_guide_fallback_key')$s$,
                          $s$'fallback:'||plm.wb_screen_contact(value->>'style_guide_fallback_key')$s$);

  -- Each later edit is confined to one branch: from its anchor to the next "elsif" or the end of the block.
  for r in
    select * from (values
      ($a$join plm.wb_style_guide_normalized t on$a$,
       array[$s$j.value->>'fallback_key'$s$],
       array[$s$plm.wb_screen_contact(j.value->>'fallback_key')$s$]),
      ($a$join plm.wb_style_guide_normalized b on$a$,
       array[$s$j.value->>'style_guide_fallback_key'$s$],
       array[$s$plm.wb_screen_contact(j.value->>'style_guide_fallback_key')$s$]),
      ($a$insert into plm.wb_style_guide_normalized($a$,
       array[$s$x->>'fallback_key'$s$, $s$x->>'label'$s$, $s$,x,encode$s$, $s$raw=x,$s$],
       array[$s$plm.wb_screen_contact(x->>'fallback_key')$s$, $s$plm.wb_screen_contact(x->>'label')$s$,
             $s$,plm.wb_screen_contact(x::text)::jsonb,encode$s$, $s$raw=plm.wb_screen_contact(x::text)::jsonb,$s$]),
      ($a$select id into b from plm.wb_style_guide_normalized$a$,
       array[$s$x->>'style_guide_fallback_key'$s$, $s$,x,encode$s$],
       array[$s$plm.wb_screen_contact(x->>'style_guide_fallback_key')$s$, $s$,plm.wb_screen_contact(x::text)::jsonb,encode$s$]),
      ($a$update plm.wb_style_guide_normalized t set status='withdrawn'$a$,
       array[$s$j.value->>'fallback_key'$s$],
       array[$s$plm.wb_screen_contact(j.value->>'fallback_key')$s$])
    ) as e(anchor, old, new)
  loop
    v_from := position(r.anchor in v_def);
    if v_from = 0 then
      raise exception '#7506: installed loader body was not recognized (%)', r.anchor;
    end if;
    v_len := position('elsif' in substr(v_def, v_from));
    if v_len = 0 then
      v_len := position('end if;' || E'\n return query' in substr(v_def, v_from));
    end if;
    if v_len = 0 then
      raise exception '#7506: end of branch not found (%)', r.anchor;
    end if;
    v_seg := substr(v_def, v_from, v_len - 1);
    v_new := v_seg;
    for i in 1 .. cardinality(r.old) loop
      if position(r.old[i] in v_new) = 0 then
        raise exception '#7506: expected text missing in branch (%)', r.anchor;
      end if;
      v_new := replace(v_new, r.old[i], r.new[i]);
    end loop;
    v_def := replace(v_def, v_seg, v_new);
  end loop;

  execute v_def;
end
$patch$;
