-- #7091: distinguish an unknown run from a completed rollback.
-- derived-from: 20261225120700
begin;
set local lock_timeout = '5s';
set local statement_timeout = '30s';

create or replace function plm.designflow_relink_items_rollback(p_run_id uuid)
returns integer[]
language plpgsql
volatile
security definer
set search_path = ''
as $$
declare
  v_done integer[];
begin
  if p_run_id is null then
    raise exception 'designflow_relink_items_rollback: run id is required';
  end if;
  lock table plm.designflow_item in share row exclusive mode;
  lock table plm.item_merch_group, plm.item_custom_value, plm.item_price, plm.licensing_attachment
    in share row exclusive mode;
  if not exists (select from plm.designflow_relink_log where run_id = p_run_id and rolled_back_at is null) then
    if not exists (select from plm.designflow_relink_log where run_id = p_run_id) then
      raise exception 'designflow_relink_items_rollback: unknown run id %', p_run_id
        using hint = 'ITEM_RELINK_UNKNOWN_RUN';
    end if;
    return '{}';
  end if;
  if exists (
    select from plm.designflow_relink_log l
    left join plm.designflow_item t on t.legacy_item_id = l.legacy_item_id
    where l.run_id = p_run_id and l.rolled_back_at is null
      and (t.canonical_item_id is distinct from l.to_item_id
        or exists (select from plm.item_merch_group x where x.item_id = l.from_item_id)
        or exists (select from plm.item_custom_value x where x.item_id = l.from_item_id)
        or exists (select from plm.item_price x where x.item_id = l.from_item_id)
        or exists (select from plm.licensing_attachment x where x.item_id = l.to_item_id)
        -- A fill's new item has no old item to return rows to: roll back the
        -- reconcile that copied them first.
        or (l.from_item_id is null and (
          exists (select from plm.item_merch_group x where x.item_id = l.to_item_id)
          or exists (select from plm.item_custom_value x where x.item_id = l.to_item_id)
          or exists (select from plm.item_price x where x.item_id = l.to_item_id))))
  ) then
    raise exception 'designflow_relink_items_rollback: a later run changed these items; roll it back first'
      using errcode = 'P0001', hint = 'ITEM_RECONCILE_ROLLBACK_SUPERSEDED';
  end if;
  update plm.item_merch_group x set item_id = l.from_item_id from plm.designflow_relink_log l
    where l.run_id = p_run_id and l.rolled_back_at is null and l.from_item_id is not null and x.item_id = l.to_item_id;
  update plm.item_custom_value x set item_id = l.from_item_id from plm.designflow_relink_log l
    where l.run_id = p_run_id and l.rolled_back_at is null and l.from_item_id is not null and x.item_id = l.to_item_id;
  update plm.item_price x set item_id = l.from_item_id from plm.designflow_relink_log l
    where l.run_id = p_run_id and l.rolled_back_at is null and l.from_item_id is not null and x.item_id = l.to_item_id;
  with u as (
    update plm.designflow_item t set canonical_item_id = l.from_item_id, match_disposition = l.from_disposition
    from plm.designflow_relink_log l
    where l.run_id = p_run_id and l.rolled_back_at is null and t.legacy_item_id = l.legacy_item_id
    returning t.legacy_item_id
  ) select coalesce(array_agg(legacy_item_id order by legacy_item_id), '{}') into v_done from u;
  update plm.designflow_relink_log set rolled_back_at = now() where run_id = p_run_id and rolled_back_at is null;
  return v_done;
end
$$;

commit;
