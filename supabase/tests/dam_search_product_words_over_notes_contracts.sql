-- u2giants/popdam3#2492: a word found in a product's own text ranks above the same word found only
-- in the packaging, assembly or legal notes of the spec sheet; the notes stay searchable.
begin;
set local search_path=pg_catalog,public,dam,extensions;

do $test$
declare
  g_product uuid; g_form uuid; g_note uuid; g_tag uuid; g_plain uuid; g uuid;
  ids uuid[]; ids2 uuid[]; n bigint; note_rank real; product_rank real; form_rank real; i int;
begin
  if has_table_privilege('authenticated','dam.search_group_product_words','SELECT')
     or has_table_privilege('anon','dam.search_group_product_words','SELECT')
     or has_function_privilege('authenticated','dam.search_group_product_text_words(uuid)','execute') then
    raise exception 'popdam3#2492: the product word list must stay private';
  end if;
  if not exists (select 1 from pg_trigger where tgrelid='public.dam_search_documents'::regclass
      and tgname='trg_sync_search_group_product_words' and tgenabled='A') then
    raise exception 'popdam3#2492: sync trigger missing or not always on';
  end if;

  insert into public.style_groups (sku, folder_path, item_description, rich_metadata) values
    ('ZQN1', '/zqn/1', repeat('long words ',300)||'zqvinyl zqsticker sheet', '{"legal":{"notes":["zqprop 65 warning"]}}') returning id into g_product;
  insert into public.style_groups (sku, folder_path, item_description, rich_metadata) values
    ('ZQN2', '/zqn/2', 'set of zqstickers', '{"compliance":{"warnings":["zqprop 65"]}}') returning id into g_form;
  insert into public.style_groups (sku, folder_path, item_description, rich_metadata) values
    ('ZQN3', '/zqn/3', 'framed canvas', '{"production_specs":{"packaging":"zqprop 65 zqsticker on back","materials":["zqcork"]}}') returning id into g_note;
  insert into public.style_groups (sku, folder_path, item_description) values
    ('ZQN4', '/zqn/4', 'planter') returning id into g_tag;
  insert into public.style_group_tags (style_group_id, tag, category, source, status, evidence)
    values (g_tag, 'zqcorners and zqsticker', 'other', 'pdf_sheet', 'active', '["sheet packaging"]');
  insert into public.style_groups (sku, folder_path, item_description) values
    ('ZQN5', '/zqn/5', 'zqsticker with no notes') returning id into g_plain;
  i := 0;
  foreach g in array array[g_product,g_form,g_note,g_tag,g_plain] loop
    i := i + 1;
    insert into public.assets (filename, relative_path, file_type, quick_hash, modified_at, file_created_at, thumbnail_url, style_group_id)
    values ('zqn'||i||'.pdf','zqn/'||i||'.pdf','pdf','zqn'||i,now(),now(),'https://example.invalid/zqn'||i||'.png',g);
    perform public.refresh_dam_search_style_group_document(g);
  end loop;

  -- only groups that carry notes are listed, with their product text and never the notes
  if (select array_agg(w.entity_id order by w.entity_id) from dam.search_group_product_words w
      where w.entity_id = any(array[g_product,g_form,g_note,g_tag,g_plain]))
     is distinct from (select array_agg(x order by x) from unnest(array[g_product,g_form,g_note,g_tag]) x) then
    raise exception 'popdam3#2492: wrong groups in the product word list';
  end if;
  if exists (select 1 from dam.search_group_product_words w where w.entity_id = any(array[g_note,g_tag])
      and w.words @@ to_tsquery('english','zqsticker'))
     or not exists (select 1 from dam.search_group_product_words w where w.entity_id = g_note
      and w.words @@ to_tsquery('english','zqcork & canvas')) then
    raise exception 'popdam3#2492: notes in the product words, or materials missing from them';
  end if;
  -- a long description is read in full, and no field label is mistaken for a product word
  if not exists (select 1 from dam.search_group_product_words w where w.entity_id = g_product
      and w.words @@ to_tsquery('english','zqvinyl & zqsticker') and not w.words @@ to_tsquery('english','cover')) then
    raise exception 'popdam3#2492: long description cut, or a field label indexed';
  end if;

  -- a product word: products first (exact, then word form), notes last, all still counted
  select array_agg(s.entity_id order by s.ordinality), min(s.total_count) into ids, n
  from public.search_dam_documents('zqsticker','{}',50,0,array['style_group'],null,0,null) with ordinality s;
  if n is distinct from 5 or not (ids[1:3] @> array[g_product,g_form,g_plain]) or ids[3] is distinct from g_form
     or not (ids[4:5] @> array[g_note,g_tag]) then
    raise exception 'popdam3#2492: zqsticker returned % %', n, ids;
  end if;
  select max(s.keyword_rank) filter (where s.entity_id=g_note), max(s.keyword_rank) filter (where s.entity_id=g_product),
         max(s.keyword_rank) filter (where s.entity_id=g_form) into note_rank, product_rank, form_rank
  from public.search_dam_documents('zqsticker','{}',50,0,array['style_group'],null,0,null) s;
  if not (note_rank between 0.01 and 0.0501 and form_rank >= 0.05 and product_rank >= 0.1 and note_rank < form_rank) then
    raise exception 'popdam3#2492: ranks note % form % product %', note_rank, form_rank, product_rank;
  end if;
  -- the general document-type path gives the same order
  select array_agg(s.entity_id order by s.ordinality) into ids2
  from public.search_dam_documents('zqsticker','{}',50,0,array['style_group','style_group'],null,0,null) with ordinality s;
  if ids2 is distinct from ids then raise exception 'popdam3#2492: the two paths differ % %', ids, ids2; end if;

  -- the note's own text is still found, in full
  select array_agg(s.entity_id), min(s.total_count) into ids, n
  from public.search_dam_documents('zqprop 65','{}',50,0,array['style_group'],null,0,null) s;
  if n is distinct from 3 or not (ids @> array[g_product,g_form,g_note]) then
    raise exception 'popdam3#2492: zqprop 65 returned % %', n, ids;
  end if;

  -- the list follows a change of the product text and a delete
  update public.style_groups set item_description='zqsticker canvas' where id=g_note;
  perform public.refresh_dam_search_style_group_document(g_note);
  if not exists (select 1 from dam.search_group_product_words w where w.entity_id=g_note and w.words @@ to_tsquery('english','zqsticker')) then
    raise exception 'popdam3#2492: product words did not follow an edit';
  end if;
  delete from public.dam_search_documents where document_type='style_group' and entity_id=g_note;
  if exists (select 1 from dam.search_group_product_words where entity_id=g_note) then
    raise exception 'popdam3#2492: product words outlived the document';
  end if;
end;
$test$;

rollback;
