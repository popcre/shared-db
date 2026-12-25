-- #8435, derived-from: 20261226170400
begin;
set local lock_timeout = '5s';
set local statement_timeout = '120s';
set local search_path = pg_catalog, public, extensions;

-- Keep scores and eligibility intact. Apply the note tier before pagination and
-- return that same order even when a note has the best picture or text score.
do $patch$
declare
  f regprocedure := 'public.search_dam_documents(text,jsonb,integer,integer,text[],extensions.vector,real,real,extensions.halfvec,real,real,boolean,boolean)'::regprocedure;
  ddl text := pg_get_functiondef(f);
begin
  if (select md5(prosrc) from pg_proc where oid = f) <> 'd49fba88ddd8f9e164b0eb9f9468853c' then
    raise exception '#8435: reconcile ranked search with 20261226170400 before applying';
  end if;
  ddl := replace(ddl, 'row_number() over (order by c.rank desc,',
    'row_number() over (order by
        (c.document_type = ''style_group'' and c.entity_id in
          (select k.entity_id from keyword_features k where k.note_only)),
        c.rank desc,');
  ddl := replace(ddl, 'r.rank,r.text_rank
    from page_documents r', 'r.rank,r.text_rank,r.rn
    from page_documents r');
  ddl := replace(ddl, 'order by p.rank desc nulls last, p.document_type nulls last, p.entity_id nulls last',
    'order by p.rn');
  execute ddl;
end;
$patch$;

-- A refresh can skip the document upsert altogether when the words did not
-- change. Reuse the document projection directly on packaging transitions.
create or replace function dam.sync_search_group_product_words()
returns trigger language plpgsql security definer
set search_path = pg_catalog, public, dam, extensions as $$
declare
  v_id uuid;
  v_words tsvector;
begin
  if tg_table_name = 'style_group_tags' then
    v_id := new.style_group_id;
    if not exists (select 1 from public.dam_search_documents
                   where document_type = 'style_group' and entity_id = v_id) then
      return null;
    end if;
  elsif tg_op = 'DELETE' then
    if old.document_type = 'style_group' then
      delete from dam.search_group_product_words where entity_id = old.entity_id;
    end if;
    return null;
  elsif new.document_type <> 'style_group' then
    return null;
  else
    v_id := new.entity_id;
  end if;
  v_words := dam.search_group_product_text_words(v_id);
  if v_words is null then
    delete from dam.search_group_product_words where entity_id = v_id;
  else
    insert into dam.search_group_product_words as w (entity_id, words) values (v_id, v_words)
    on conflict (entity_id) do update set words = excluded.words
    where w.words is distinct from excluded.words;
  end if;
  return null;
end;
$$;

create trigger trg_sync_search_group_tag_evidence
  after update of evidence on public.style_group_tags
  for each row when (new.status = 'active' and
    coalesce(old.evidence ? 'sheet packaging', false) <> coalesce(new.evidence ? 'sheet packaging', false))
  execute function dam.sync_search_group_product_words();
alter table public.style_group_tags enable always trigger trg_sync_search_group_tag_evidence;

-- Repair existing stale rows in either direction, including groups that
-- gained their first packaging tag or lost their last one.
with affected as (
  select entity_id from dam.search_group_product_words
  union
  select style_group_id from public.style_group_tags
  where status = 'active' and evidence ? 'sheet packaging'
), refreshed as materialized (
  select d.entity_id, dam.search_group_product_text_words(d.entity_id) words
  from public.dam_search_documents d join affected a using (entity_id)
  where d.document_type = 'style_group'
)
merge into dam.search_group_product_words w using refreshed r on w.entity_id = r.entity_id
when matched and r.words is null then delete
when matched and w.words is distinct from r.words then update set words = r.words
when not matched and r.words is not null then insert (entity_id, words) values (r.entity_id, r.words);
commit;
