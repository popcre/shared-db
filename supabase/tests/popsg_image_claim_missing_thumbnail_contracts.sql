-- Contracts for 20261226164610_popsg_image_claim_skips_missing_thumbnails.sql (#8172).
begin;

insert into public.style_guide_files
  (id, root_label, relative_path, directory_path, filename, basename_no_ext,
   file_extension, normalized_name, property_folder, style_guide_folder,
   size_bytes, modified_at, is_active, thumbnail_url)
select v.id::uuid, 'ZZ8172', 'TestLicensor/Claim/' || v.name || '.pdf', 'Claim', v.name || '.pdf', v.name,
       'pdf', v.name, 'TestProperty', 'Claim', 100, '2026-10-01', true, v.thumb
  from (values
    ('81720000-0000-4000-8000-000000000001', 'ready-one', 'https://example.invalid/1.jpg'),
    ('81720000-0000-4000-8000-000000000002', 'ready-two', 'https://example.invalid/2.jpg'),
    ('81720000-0000-4000-8000-000000000003', 'blank', ''),
    ('81720000-0000-4000-8000-000000000004', 'missing', null)) v(id, name, thumb);

create temporary table zz8172_before on commit drop as
select public.get_sg_search_embedding_status() as report;

insert into public.style_guide_search_documents
  (style_guide_file_id, root_label, licensor_name, property_folder, style_guide_folder,
   style_guide_name, directory_path, relative_path, filename, file_extension,
   tag_names, size_bytes, modified_at, thumbnail_url, is_active,
   pdf_text_status, pdf_text_length, source_identity, content_sha256, search_vector)
select f.id, f.root_label, 'TestLicensor', f.property_folder, f.style_guide_folder,
       f.style_guide_folder, f.directory_path, f.relative_path, f.filename,
       f.file_extension, array['zz8172-tag'], f.size_bytes, f.modified_at,
       f.thumbnail_url, true, null, 0, 'zz8172-' || f.filename, 'zz8172-' || f.filename,
       to_tsvector('simple', f.filename)
  from public.style_guide_files f where f.root_label = 'ZZ8172';

do $contracts$
declare
  v_a uuid[];
  v_b uuid[];
  v_late constant uuid := '81720000-0000-4000-8000-000000000004';
  v_line text;
  v_plan text := '';
  v_before jsonb := (select report from zz8172_before);
  v_after jsonb;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);

  -- blank and missing thumbnails wait; they are not pending work
  v_after := public.get_sg_search_embedding_status();
  if (v_after->>'pending_documents')::bigint - (v_before->>'pending_documents')::bigint <> 2
     or (v_after->>'waiting_for_thumbnail_documents')::bigint - (v_before->>'waiting_for_thumbnail_documents')::bigint <> 2
     or (select h.pending from public.get_search_embedding_health() h where h.corpus = 'popsg')
        is distinct from (v_after->>'pending_documents')::bigint then
    raise exception 'blank and missing thumbnails must wait, not count as pending: % to %', v_before, v_after;
  end if;

  -- blank thumbnail is not claimable (nor is a missing one)
  select coalesce(array_agg(c.style_guide_file_id), '{}') into v_a
    from public.claim_sg_search_embedding_documents(1000, 'zz8172-a') c
    join public.style_guide_files f on f.id = c.style_guide_file_id
   where f.root_label = 'ZZ8172';
  if not (v_a @> array['81720000-0000-4000-8000-000000000001', '81720000-0000-4000-8000-000000000002']::uuid[]
          and cardinality(v_a) = 2) then
    raise exception 'blank thumbnail is not claimable: claimed %', v_a;
  end if;

  -- concurrent claims do not overlap: a second worker gets no leased document
  -- (row locking between live connections is unchanged: for update skip locked)
  select coalesce(array_agg(c.style_guide_file_id), '{}') into v_b
    from public.claim_sg_search_embedding_documents(1000, 'zz8172-b') c;
  if v_a && v_b then
    raise exception 'concurrent claims do not overlap: % and %', v_a, v_b;
  end if;

  -- late thumbnail becomes claimable, through the normal search refresh
  update public.style_guide_files set thumbnail_url = 'https://example.invalid/late.jpg' where id = v_late;
  perform public.refresh_style_guide_matviews(null, 50000, 'search');
  if not exists (select 1 from public.claim_sg_search_embedding_documents(1000, 'zz8172-b') c
                  where c.style_guide_file_id = v_late) then
    raise exception 'late thumbnail becomes claimable: it was not claimed';
  end if;

  -- the claim's document predicate can use the new index; the broader ones are
  -- dropped (and rolled back) so that they cannot answer in its place
  drop index public.idx_sg_search_documents_embedding_pending;
  drop index public.idx_sg_search_documents_meter_pending;
  drop index public.idx_sg_search_documents_claim_pending;
  set local enable_seqscan = off;
  set local enable_bitmapscan = off;
  for v_line in execute $q$explain (costs off)
    select style_guide_file_id from public.style_guide_search_documents d
     where d.is_active and d.content_sha256 is not null and d.embedding is null and d.thumbnail_url <> ''
     order by d.document_updated_at, d.style_guide_file_id limit 1$q$ loop
    v_plan := v_plan || v_line || E'\n';
  end loop;
  if v_plan not like '%idx_sg_search_documents_image_claim%' or v_plan like '%Sort%' then
    raise exception 'claim predicate cannot walk the new index in order: %', v_plan;
  end if;

  if has_function_privilege('anon', 'public.claim_sg_search_embedding_documents(integer,text,integer)', 'execute')
     or has_function_privilege('authenticated', 'public.claim_sg_search_embedding_documents(integer,text,integer)', 'execute')
     or not has_function_privilege('service_role', 'public.claim_sg_search_embedding_documents(integer,text,integer)', 'execute')
     or not has_function_privilege('dam_image_embed_worker', 'public.claim_sg_search_embedding_documents(integer,text,integer)', 'execute') then
    raise exception 'claim grants changed';
  end if;
end
$contracts$;

rollback;
