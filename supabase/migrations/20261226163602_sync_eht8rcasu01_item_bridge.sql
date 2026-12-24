-- derived-from: none
-- catalog-verification: no-op data only, verifies the original item link after synchronizing the bridge.
-- #8099: finish the Generic move from 20261226160319 for buy-sheet matching.
do $sync$
declare
  v_row public.style_tracker_rows%rowtype;
  v_item_id uuid;
begin
  perform set_config('lock_timeout', '5s', true);
  select * into v_row from public.style_tracker_rows
   where id = '8186bafc-5613-4877-8d04-71b7186cd8de' for update;
  if not found then
    return;
  end if;
  if (v_row.sku, v_row.tracker_type, v_row.source_sheet)
     is distinct from ('EHT8RCASU01', 'generic', 'Generic.Style') then
    raise exception '#8099: expected EHT8RCASU01 on the Generic tab';
  end if;

  select plm_item_id into v_item_id from plm.style_tracker_item_bridge
   where style_tracker_row_id = v_row.id for update;
  if v_item_id is null then
    raise exception '#8099: EHT8RCASU01 has no linked item';
  end if;

  update plm.style_tracker_item_bridge
     set tracker_type = v_row.tracker_type,
         source_sheet = v_row.source_sheet,
         source_row_number = v_row.source_row_number
   where style_tracker_row_id = v_row.id and tracker_type = 'licensed';

  if not exists (
    select 1 from public.style_tracker_rows t
    join plm.style_tracker_item_bridge b
      on b.style_tracker_row_id = t.id and b.tracker_type = t.tracker_type
    where t.id = v_row.id and t.tracker_type = 'generic' and b.plm_item_id = v_item_id
  ) then
    raise exception '#8099: Generic EHT8RCASU01 lost its original item link';
  end if;
end $sync$;
