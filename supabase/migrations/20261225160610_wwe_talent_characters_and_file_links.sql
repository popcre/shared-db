-- derived-from: none
-- Issue popcre/shared-db#7456 (claim). Curated Master Data load approved by the owner in chat
-- on 2026-12-03 ("yes, add them and link the files").
-- Talent names are read inside the database from the landed WWE photo library.
-- The reviewed folder inventory predates the original #7456 change. Later captures
-- can refresh photo evidence for those folders but cannot curate new characters.
--
-- The exclusion IDs are the events, shows, crowds and two-person collections
-- reviewed in #7456. Keep the IDs opaque here because the portal labels are licensed.

do $curate$
declare
  v_excluded constant text[] := array[
    '1166', '6195', '6198', '6199', '6200', '7271', '6201', '6202', '6203', '6204',
    '6205', '2302', '6206', '6208', '6207', '6209', '6210', '6211', '6212', '6280',
    '6213', '6214', '6215', '6282', '6216', '6217', '6218', '6219', '6193', '7273',
    '3062', '3742', '9567', '631', '9098', '3673', '301', '3347'
  ];
  v_capture_id uuid;
  v_captured_at timestamptz;
  v_licensor_id uuid;
  v_character_id uuid;
  v_linked integer := 0;
  talent record;
begin
  select id, source_captured_at into v_capture_id, v_captured_at
  from plm.wwe_creative_capture
  where status = 'complete'
  order by source_captured_at desc, capture_key desc
  limit 1;

  v_licensor_id := (select id from core.licensor where code = 'WW');
  if v_capture_id is null then
    -- A from-empty replay has neither the ColdLion WWE licensor nor the private capture.
    if v_licensor_id is null and not exists (select 1 from plm.wwe_creative_capture) then
      raise notice '#7456: WWE source and licensor absent; no data to curate';
      return;
    end if;
    raise exception '#7456: no complete WWE creative capture for the reviewed inventory';
  end if;
  if v_licensor_id is null then
    raise exception '#7456: WWE licensor is missing';
  end if;
  if v_captured_at > timestamptz '2026-12-03 11:32:33-05' then
    raise exception '#7456: WWE folder inventory changed after review; review exclusions again';
  end if;

  if (select count(*) from plm.wwe_asset_folder
      where capture_id = v_capture_id and folder_depth = 1
        and folder_source_id = any(v_excluded)) <> cardinality(v_excluded) then
    raise exception '#7456: WWE folder exclusions do not match the reviewed capture';
  end if;

  for talent in
    select folder_source_id as source_id,
           btrim(regexp_replace(folder_label, '_([^_]+)_', '"\1"', 'g')) as name
    from plm.wwe_asset_folder
    where capture_id = v_capture_id and folder_depth = 1
      and folder_source_id <> all(v_excluded)
    order by folder_source_id
  loop
    -- Exact name ignoring case and surrounding whitespace. A scalar lookup
    -- rejects multiple matches. Never use article stripping or a first-row tie break.
    v_character_id := (
      select id from core.character
      where licensor_id = v_licensor_id and lower(btrim(name)) = lower(talent.name)
    );

    if v_character_id is null then
      insert into core.character (licensor_id, name, code, status, metadata)
      values (v_licensor_id, talent.name, 'wwe_bam:' || talent.source_id, 'active',
              jsonb_build_object('issue', 'popcre/shared-db#7456',
                                 'loaded_by', 'shared-db migration 20261225160610',
                                 'source_system', 'wwe_bam', 'source_table', 'plm.wwe_asset_folder',
                                 'source_id', talent.source_id))
      returning id into v_character_id;
    end if;

    insert into core.taxonomy_source_ref as ref
      (entity_schema, entity_table, entity_id, source_system, source_table, source_id,
       source_name, confidence, raw)
    values ('core', 'character', v_character_id, 'wwe_bam', 'plm.wwe_asset_folder',
            talent.source_id, talent.name, 'verified',
            jsonb_build_object('issue', 'popcre/shared-db#7456',
                               'loaded_by', 'shared-db migration 20261225160610'))
    on conflict (source_system, source_table, source_id) do update
      set source_name = excluded.source_name, missing_since = null
      where ref.entity_schema = excluded.entity_schema
        and ref.entity_table = excluded.entity_table
        and ref.entity_id = excluded.entity_id;

    if not found then
      raise exception '#7456: WWE folder is already linked to a different entity';
    end if;
    v_linked := v_linked + 1;
  end loop;

  if v_linked = 0 then
    raise exception '#7456: reviewed WWE capture has no eligible talent folders';
  end if;

  update core.taxonomy_source_ref r
  set missing_since = now()
  where r.entity_schema = 'core'
    and r.entity_table = 'character'
    and r.source_system = 'wwe_bam'
    and r.source_table = 'plm.wwe_asset_folder'
    and r.source_licensor_id = v_licensor_id
    and r.missing_since is null
    and not exists (
      select 1 from plm.wwe_asset_folder f
      where f.capture_id = v_capture_id and f.folder_depth = 1
        and f.folder_source_id = r.source_id and f.folder_source_id <> all(v_excluded)
    );
end
$curate$;

create index idx_wwe_asset_capture_file_name_norm
  on plm.wwe_asset (capture_id, public.file_name_norm(file_name));

create or replace function public.popsg_file_scrape_characters(p_file_ids uuid[])
returns table (style_guide_file_id uuid, character_id uuid)
language sql
stable
security definer
set search_path = 'pg_catalog'
set statement_timeout = '15s'
as $function$
  with sgf as (
    select f.id, public.file_name_norm(f.filename) as fn
    from public.style_guide_files f
    where f.id = any(coalesce(p_file_ids, '{}'::uuid[]))
      and f.is_active
      and public.file_name_norm(f.filename) is not null
  ),
  hits as (
    -- Disney DCP Vault
    select sgf.id, r.entity_id
    from sgf
    join plm.dcp_asset a on a.sku_sg_file_key = sgf.fn
    join plm.dcp_asset_character_observation o on o.dcp_asset_id = a.id
    join plm.dcp_character dc on dc.id = o.dcp_character_id
    join core.taxonomy_source_ref r
      on r.entity_schema = 'core'
     and r.entity_table = 'character'
     and r.source_table = 'plm.dcp_character'
     and r.source_id = dc.source_id
     and r.missing_since is null

    union all
    -- Marvel DCP Vault
    select sgf.id, r.entity_id
    from sgf
    join plm.marvel_dcp_asset a on a.sku_sg_file_key = sgf.fn
    join plm.marvel_dcp_asset_character_observation o on o.marvel_dcp_asset_id = a.id
    join plm.marvel_dcp_character dc on dc.id = o.marvel_dcp_character_id
    join core.taxonomy_source_ref r
      on r.entity_schema = 'core'
     and r.entity_table = 'character'
     and r.source_table = 'plm.marvel_dcp_character'
     and r.source_id = dc.source_id
     and r.missing_since is null

    union all
    -- Lucasfilm / Star Wars DCP Vault
    select sgf.id, r.entity_id
    from sgf
    join plm.lucasfilm_dcp_asset a on a.sku_sg_file_key = sgf.fn
    join plm.lucasfilm_dcp_asset_character_observation o on o.lucasfilm_dcp_asset_id = a.id
    join plm.lucasfilm_dcp_character dc on dc.id = o.lucasfilm_dcp_character_id
    join core.taxonomy_source_ref r
      on r.entity_schema = 'core'
     and r.entity_table = 'character'
     and r.source_table = 'plm.lucasfilm_dcp_character'
     and r.source_id = dc.source_id
     and r.missing_since is null

    union all
    -- Warner Bros. STARLABS
    select sgf.id, r.entity_id
    from sgf
    join plm.wb_asset_normalized a on a.sku_sg_file_key = sgf.fn
    join plm.wb_asset_character_normalized o on o.asset_id = a.id
    join plm.wb_character_normalized wc on wc.id = o.character_id
    join core.taxonomy_source_ref r
      on r.entity_schema = 'core'
     and r.entity_table = 'character'
     and r.source_table = 'plm.wb_character_normalized'
     and r.source_id = wc.source_namespace || ':' || coalesce(nullif(wc.source_id, ''), wc.fallback_key)
     and r.missing_since is null

    union all
    -- Peanuts (Tenovos)
    select sgf.id, r.entity_id
    from sgf
    join plm.peanuts_asset a on a.sku_sg_file_key = sgf.fn
    join plm.peanuts_asset_character o
      on o.capture_id = a.capture_id and o.source_object_id = a.source_object_id
    join core.taxonomy_source_ref r
      on r.entity_schema = 'core'
     and r.entity_table = 'character'
     and r.source_table = 'plm.peanuts_character'
     and r.source_id = o.character_key
     and r.missing_since is null

    union all
    -- Sesame Workshop (NetX)
    select sgf.id, r.entity_id
    from sgf
    join plm.sesame_asset a on a.sku_sg_file_key = sgf.fn
    join plm.sesame_asset_character o
      on o.capture_id = a.capture_id
     and o.asset_source_id = a.asset_source_id
     and o.field_generation = 'current'
    join core.taxonomy_source_ref r
      on r.entity_schema = 'core'
     and r.entity_table = 'character'
     and r.source_table = 'plm.sesame_character'
     and r.source_id = o.value_key
     and r.missing_since is null

    union all
    -- Paramount Creative Library
    select sgf.id, r.entity_id
    from sgf
    join plm.pmt_asset a on public.file_name_norm(a.asset_name) = sgf.fn
    join plm.pmt_asset_character o
      on o.capture_id = a.capture_id and o.asset_id = a.asset_id
    join core.taxonomy_source_ref r
      on r.entity_schema = 'core'
     and r.entity_table = 'character'
     and r.source_table = 'plm.pmt_character'
     and r.source_id = o.character_source_id
     and r.missing_since is null

    union all
    -- WildBrain (Tenovos)
    select sgf.id, r.entity_id
    from sgf
    join plm.wildbrain_asset a on public.file_name_norm(a.original_file_name) = sgf.fn
    join plm.wildbrain_asset_character o
      on o.capture_id = a.capture_id and o.asset_source_id = a.asset_source_id
    join core.taxonomy_source_ref r
      on r.entity_schema = 'core'
     and r.entity_table = 'character'
     and r.source_table = 'plm.wildbrain_character'
     and r.source_id = o.character_source_id
     and r.missing_since is null

    union all
    -- NBCU Creative Asset Factory
    select sgf.id, r.entity_id
    from sgf
    join plm.nbcu_asset a on a.sku_sg_file_key = sgf.fn
    join plm.nbcu_asset_character o
      on o.capture_id = a.capture_id and o.asset_source_key = a.asset_source_key
    join core.taxonomy_source_ref r
      on r.entity_schema = 'core'
     and r.entity_table = 'character'
     and r.source_table = 'plm.nbcu_character'
     and r.source_id = o.character_key
     and r.missing_since is null
    union all
    -- WWE BAM: infer photo-to-character links from the curated talent folders.
    select sgf.id, r.entity_id
    from sgf
    join plm.wwe_asset a
      on public.file_name_norm(a.file_name) = sgf.fn
     and a.capture_id = (
       select id from plm.wwe_creative_capture
       where status = 'complete'
       order by source_captured_at desc, capture_key desc
       limit 1
     )
    join plm.wwe_asset_folder_member m
      on m.capture_id = a.capture_id and m.asset_source_id = a.asset_source_id
    join lateral (
      with recursive ancestors as (
        select f.folder_source_id, f.parent_folder_source_id, f.folder_label, f.folder_depth
        from plm.wwe_asset_folder f
        where f.capture_id = m.capture_id and f.folder_source_id = m.folder_source_id
        union all
        select p.folder_source_id, p.parent_folder_source_id, p.folder_label, p.folder_depth
        from ancestors f
        join plm.wwe_asset_folder p
          on p.capture_id = m.capture_id and p.folder_source_id = f.parent_folder_source_id
         and p.folder_depth < f.folder_depth
      )
      select folder_source_id, folder_label from ancestors where folder_depth = 1
    ) t on true
    join core.taxonomy_source_ref r
      on r.entity_schema = 'core'
     and r.entity_table = 'character'
     and r.source_system = 'wwe_bam'
     and r.source_table = 'plm.wwe_asset_folder'
     and r.source_id = t.folder_source_id
     and lower(btrim(r.source_name)) =
         lower(btrim(regexp_replace(t.folder_label, '_([^_]+)_', '"\1"', 'g')))
     and r.missing_since is null
  )
  select distinct hits.id as style_guide_file_id, cc.id as character_id
  from hits
  join core.character cc
    on cc.id = hits.entity_id
   -- Other licensors can still match portal-withdrawn assets for older PopSG files.
   -- All branches exclude archived/deleted characters.
   and coalesce(cc.status::text, '') not in ('archived', 'deleted');
$function$;

comment on function public.popsg_file_scrape_characters(uuid[]) is
  'Worker-only lookup of active PopSG files by normalized filename and licensor scrape evidence. '
  'WWE matches are inferred from photo membership in curated talent folders in the latest complete capture.';

revoke all on function public.popsg_file_scrape_characters(uuid[]) from public, anon, authenticated;
grant execute on function public.popsg_file_scrape_characters(uuid[]) to service_role;
