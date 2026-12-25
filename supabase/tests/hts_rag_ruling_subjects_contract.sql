-- Contract for popcre/shared-db#7528: the cleaned-subject table follows every
-- ruling, no application login can reach it, and v2 ranks subjects from it.
do $catalog$
declare
  v_role text;
begin
  if not exists (
    select 1 from pg_indexes
    where schemaname = 'hts_rag' and indexname = 'hts_rag_ruling_subjects_trgm_idx' and indexdef ilike '%USING gin%'
  ) then
    raise exception 'GIN index hts_rag_ruling_subjects_trgm_idx missing or malformed';
  end if;
  if not (select relrowsecurity from pg_class where oid = 'hts_rag.hts_rag_ruling_subjects'::regclass) then
    raise exception 'RLS must be enabled on hts_rag.hts_rag_ruling_subjects';
  end if;
  foreach v_role in array array['anon','authenticated','service_role',
                                'designflow_hts_prod_runtime','designflow_hts_alsand_runtime',
                                'designflow_hts_prod_worker','designflow_hts_alsand_worker'] loop
    if has_table_privilege(v_role, 'hts_rag.hts_rag_ruling_subjects', 'SELECT,INSERT,UPDATE,DELETE') then
      raise exception '% must not reach hts_rag.hts_rag_ruling_subjects', v_role;
    end if;
  end loop;
  if exists (
    select 1 from hts_rag.hts_rag_rulings r
    left join hts_rag.hts_rag_ruling_subjects s on s.ruling_number = r.ruling_number
    where (s.subject_clean, s.ruling_date) is distinct from
      (case when r.effective_status = 'active' and not coalesce(r.operationally_revoked, false) then hts_rag.hts_rag_trgm_subject(r.subject) end,
       case when r.effective_status = 'active' and not coalesce(r.operationally_revoked, false) and r.subject is not null then r.ruling_date end)
  ) then
    raise exception 'hts_rag_ruling_subjects does not match hts_rag_rulings';
  end if;
end
$catalog$;

begin;
insert into hts_rag.hts_rag_rulings (ruling_number, subject, full_text, full_text_hash, ruling_date, source_environment, effective_status)
values
  ('ZSB001', 'The tariff classification of a quixotic zebrawood bunting', 'text one', 'zsb1', '2026-12-01', 'alsand', 'active'),
  ('ZSB002', 'Quixotic zebrawood bunting', 'text two', 'zsb2', '2026-12-02', 'alsand', 'active'),
  ('ZSB003', 'Quixotic zebrawood bunting, out of scope', 'text three', 'zsb3', '2026-12-03', 'alsand', 'active'),
  ('ZSB004', 'Quixotic zebrawood bunting, chapter 63', 'text four', 'zsb4', '2026-11-01', 'alsand', 'active');
insert into hts_rag.hts_rag_ruling_scope_labels (ruling_number, label_version, scope_label, in_scope, method, source_environment)
values ('ZSB003', 'scope-labels-v1', 'marking', false, 'rule', 'alsand');

do $behavior$
declare
  v_ranks constant text := $q$
    select string_agg(h.ruling_number || ':' || h.trgm_rank, ' ' order by h.trgm_rank)
    from hts_rag.hts_rag_search_rulings_v2('quixotic zebrawood bunting', null, 20, null, 5) h
    where h.ruling_number like 'ZSB%' and h.trgm_rank is not null $q$;
  v_got text;
begin
  if (select subject_clean from hts_rag.hts_rag_ruling_subjects where ruling_number = 'ZSB001') is distinct from 'a quixotic zebrawood bunting' then
    raise exception 'an inserted ruling did not get its cleaned subject';
  end if;
  -- Equal similarity: the newer ruling comes first; the out-of-scope one never appears.
  execute v_ranks into v_got;
  if v_got is distinct from 'ZSB002:1 ZSB001:2 ZSB004:3' then
    raise exception 'unexpected subject ranking: %', v_got;
  end if;

  update hts_rag.hts_rag_rulings set operationally_revoked = true where ruling_number = 'ZSB002';
  update hts_rag.hts_rag_rulings set subject = 'Unrelated porcelain' where ruling_number = 'ZSB004';
  execute v_ranks into v_got;
  if v_got is distinct from 'ZSB001:1' then
    raise exception 'a revoked or renamed ruling still ranks: %', v_got;
  end if;

  update hts_rag.hts_rag_rulings set operationally_revoked = false, ruling_date = '2020-01-01' where ruling_number = 'ZSB002';
  execute v_ranks into v_got;
  if v_got is distinct from 'ZSB001:1 ZSB002:2' then
    raise exception 'a restored ruling did not return with its new date: %', v_got;
  end if;
end
$behavior$;
rollback;
