-- Contract for 20261227014440_popsg_active_pdf_index.sql (u2giants/popdam3#2634).
-- The predicate must stay the one claim_style_guide_pdf_text uses, or the planner cannot use the index.
begin;
do $contract$
declare
  v_def text;
  v_ok boolean;
begin
  select pg_get_indexdef(i.indexrelid), i.indisvalid and i.indisready into v_def, v_ok
    from pg_index i where i.indexrelid = to_regclass('public.idx_sgf_active_pdf_ids');
  if v_def is null or not v_ok then
    raise exception 'FAILED: idx_sgf_active_pdf_ids is missing or not valid';
  end if;
  if substring(v_def from ' (ON .*)$') is distinct from
     'ON public.style_guide_files USING btree (id) WHERE (is_active AND (lower(COALESCE(file_extension, ''''::text)) = ANY (ARRAY[''pdf''::text, ''.pdf''::text])))' then
    raise exception 'FAILED: wrong index definition: %', v_def;
  end if;
  if pg_get_functiondef('public.claim_style_guide_pdf_text(text,integer,interval,integer)'::regprocedure)
     not like '%lower(coalesce(f.file_extension, '''')) in (''pdf'', ''.pdf'')%' then
    raise exception 'FAILED: the claim no longer asks for active PDFs the way the index lists them';
  end if;
  raise notice 'PASSED: active PopSG PDFs are indexed for the claim';
end $contract$;
rollback;
