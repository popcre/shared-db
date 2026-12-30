-- #8680: load_pdf_answers fills blank values only and undo_pdf_answers takes back only its own.
-- Run inside begin; ... rollback; by database-contract-tests. All values ZZTEST.
do $$
declare
  a_blank uuid; a_full uuid; a_later uuid; s_blank uuid; s_typed uuid;
  v_guide uuid; v_pattern uuid; v_run text := 'zztest-8680'; v_rows jsonb; v_n integer; v_got text;
begin
  if has_function_privilege('authenticated', 'public.load_pdf_answers(text,jsonb)', 'execute')
     or has_function_privilege('anon', 'public.load_pdf_answers(text,jsonb)', 'execute')
     or has_function_privilege('authenticated', 'public.undo_pdf_answers(text,uuid[],integer)', 'execute')
     or has_function_privilege('anon', 'public.undo_pdf_answers(text,uuid[],integer)', 'execute')
     or has_table_privilege('authenticated', 'dam.pdf_answer_loads', 'select')
     or not has_function_privilege('service_role', 'public.load_pdf_answers(text,jsonb)', 'execute') then
    raise exception '#8680: wrong privileges';
  end if;

  insert into public.assets (filename, relative_path, file_type, quick_hash, modified_at)
    values ('zz8680a.pdf', 'zz8680/a.pdf', 'pdf', 'zz8680a', now()) returning id into a_blank;
  insert into public.assets (filename, relative_path, file_type, quick_hash, modified_at, content_type, ai_description)
    values ('zz8680b.pdf', 'zz8680/b.pdf', 'pdf', 'zz8680b', now(), 'licensing_sheet', 'zztest staff words') returning id into a_full;
  insert into public.assets (filename, relative_path, file_type, quick_hash, modified_at)
    values ('zz8680c.pdf', 'zz8680/c.pdf', 'pdf', 'zz8680c', now()) returning id into a_later;
  insert into public.pdf_text_samples (asset_id, filename, relative_path, extraction_method, extracted_text)
    select a.id, a.filename, a.relative_path, 'zztest', 'zztest text' from public.assets a where a.id in (a_blank, a_full, a_later);

  insert into public.style_guide_files (root_label, relative_path, directory_path, filename, basename_no_ext, normalized_name, file_extension, is_active)
    values ('zz8680', 'zz8680/s1.pdf', 'zz8680', 's1.pdf', 's1', 's1', 'pdf', true) returning id into s_blank;
  insert into public.style_guide_files (root_label, relative_path, directory_path, filename, basename_no_ext, normalized_name, file_extension, is_active)
    values ('zz8680', 'zz8680/s2.pdf', 'zz8680', 's2.pdf', 's2', 's2', 'pdf', true) returning id into s_typed;
  insert into public.style_guide_pdf_text (style_guide_file_id, content_identity, status, extracted_text)
    select f.id, 'zztest', 'extracted', 'zztest text' from public.style_guide_files f where f.id in (s_blank, s_typed)
    on conflict (style_guide_file_id) do update set status = 'extracted', extracted_text = excluded.extracted_text;
  insert into public.style_guide_search_documents (style_guide_file_id, root_label, style_guide_name, directory_path, relative_path, filename, file_extension, is_active, source_identity, search_vector)
    select f.id, f.root_label, 'zz', f.directory_path, f.relative_path, f.filename, f.file_extension, true, 'zztest', ''::tsvector
      from public.style_guide_files f where f.id in (s_blank, s_typed)
    on conflict (style_guide_file_id) do nothing;
  insert into public.style_guide_tags (tag, normalized_tag, facet, display_name) values ('style guide', 'style guide', 'asset_type', 'Style Guide')
    on conflict (normalized_tag) do nothing;
  insert into public.style_guide_tags (tag, normalized_tag, facet, display_name) values ('pattern', 'pattern', 'asset_type', 'Pattern')
    on conflict (normalized_tag) do nothing;
  select id into v_guide from public.style_guide_tags where normalized_tag = 'style guide';
  select id into v_pattern from public.style_guide_tags where normalized_tag = 'pattern';
  insert into public.style_guide_file_tags (style_guide_file_id, tag_id, source, facet, status) values (s_typed, v_pattern, 'manual', 'asset_type', 'accepted');

  select jsonb_agg(jsonb_build_object('app', x.app, 'file_id', x.id, 'document_type', x.t, 'type_confidence', 0.9,
           'summary', 'zzsummaryword for a file', 'summary_confidence', 0.9, 'text_md5', md5('zztest text')))
    into v_rows
    from (values ('popdam', a_blank, 'tech_pack'), ('popdam', a_full, 'tech_pack'), ('popdam', a_later, 'tech_pack'),
                 ('popsg', s_blank, 'style guide'), ('popsg', s_typed, 'style guide')) x(app, id, t);

  set local role service_role;
  -- A file whose text changed is left alone.
  select l.type_result into v_got from public.load_pdf_answers(v_run, jsonb_build_array((v_rows->0) || '{"text_md5":"x"}')) l;
  if v_got is distinct from 'file gone or changed' then raise exception '#8680: loaded a changed file (%)', v_got; end if;

  select count(*) into v_n from public.load_pdf_answers(v_run, v_rows) l where l.type_result = 'filled';
  if v_n <> 3 then raise exception '#8680: expected 3 types filled, got %', v_n; end if;
  select count(*) into v_n from public.load_pdf_answers(v_run, v_rows) l where 'filled' in (l.type_result, l.summary_result);
  if v_n <> 0 then raise exception '#8680: a second load filled % again', v_n; end if;
  reset role;

  if not exists (select 1 from public.assets where id = a_blank and content_type = 'tech_pack' and ai_description like 'zzsummaryword%') then
    raise exception '#8680: blank PopDAM values were not filled';
  end if;
  if not exists (select 1 from public.assets where id = a_full and content_type = 'licensing_sheet' and ai_description = 'zztest staff words') then
    raise exception '#8680: an existing PopDAM value was overwritten';
  end if;
  if position('zzsummaryword' in (select search_text from public.dam_search_documents where document_type = 'asset' and entity_id = a_blank)) = 0 then
    raise exception '#8680: PopDAM search does not hold the summary';
  end if;
  if exists (select 1 from public.style_guide_file_tags where style_guide_file_id = s_typed and source = 'document_text') then
    raise exception '#8680: a style guide that already has a type got a second one';
  end if;
  select count(*) into v_n from public.style_guide_search_documents
   where style_guide_file_id in (s_blank, s_typed) and search_vector @@ to_tsquery('simple', 'zzsummaryword');
  if v_n <> 2 then raise exception '#8680: PopSG search finds % of 2 summaries', v_n; end if;
  -- Any other rebuild of the search text keeps the summary.
  update public.style_guide_search_documents set search_vector = to_tsvector('simple', 'other') where style_guide_file_id = s_blank;
  if not exists (select 1 from public.style_guide_search_documents where style_guide_file_id = s_blank and search_vector @@ to_tsquery('simple', 'zzsummaryword')) then
    raise exception '#8680: a rebuild lost the summary';
  end if;

  -- Another job tags one file after the load: undo must leave it alone.
  update public.assets set ai_tagged_at = now() + interval '1 second' where id = a_later;
  set local role service_role;
  v_n := public.undo_pdf_answers(v_run);
  if v_n <> 4 then raise exception '#8680: undo handled % files, expected 4', v_n; end if;
  if public.undo_pdf_answers(v_run) <> 0 then raise exception '#8680: undo ran twice'; end if;
  reset role;

  if not exists (select 1 from public.assets where id = a_blank and content_type is null and ai_description is null) then
    raise exception '#8680: undo left a loaded PopDAM value';
  end if;
  if not exists (select 1 from public.assets where id = a_full and content_type = 'licensing_sheet' and ai_description = 'zztest staff words')
     or not exists (select 1 from public.assets where id = a_later and content_type = 'tech_pack') then
    raise exception '#8680: undo removed a value it does not own';
  end if;
  if exists (select 1 from public.style_guide_file_tags where style_guide_file_id in (s_blank, s_typed) and source = 'document_text')
     or not exists (select 1 from public.style_guide_file_tags where style_guide_file_id = s_typed and source = 'manual')
     or exists (select 1 from public.style_guide_search_documents where style_guide_file_id in (s_blank, s_typed)
                 and search_vector @@ to_tsquery('simple', 'zzsummaryword')) then
    raise exception '#8680: undo did not restore PopSG';
  end if;
end;
$$;
