-- Work issue popcre/shared-db#6854 (version 20261226015809). DATA ONLY, no structure, permission, policy or trigger change.
-- Acknowledges the three open 'coldlion_core_property_sync' skip alerts whose codes are now resolved.
-- Without this the newest open row is reported again as a new issue every time the old one is closed
-- (tools/report-coldlion-property-skip-alert.mjs reads every unacknowledged row).
-- An alert is acknowledged only when no code in it is still an active CW001 or SP001 MG06 value
-- without a core.property row. Otherwise it stays open. Uses the audited acknowledgement function,
-- which only appends to the row. A database without these rows does nothing.

set lock_timeout = '5s';
set statement_timeout = '60s';

select plm.acknowledge_taxonomy_sync_alert(
         a.id,
         jsonb_build_object(
           'actor_type', 'automation',
           'actor', 'shared-db migration 20261226015809',
           'on_behalf_of', 'Albert Hazan',
           'reason', 'Every skipped code now has a shared property row or is no longer a licensed active value.',
           'evidence', 'popcre/shared-db#6854'))
  from plm.taxonomy_sync_alert a
 where a.id in ('608529fc-e9e9-40d6-98d0-4324bb195958',
                'a99d7e9f-a0e7-4621-bbb8-c18f16cfa04b',
                '394e5efc-f6b1-40ae-b303-f07110da3fb5')
   and a.source_name = 'coldlion_core_property_sync'
   and a.acknowledged_at is null
   and not exists (
         select 1
           from jsonb_array_elements_text(a.payload->'codes') as c(code)
          where not exists (select 1 from core.property p where p.code = c.code)
            and exists (select 1 from coldlion.merch_group_detail d
                         where d.company_code = 'EDGEHOME' and d.division_code in ('CW001', 'SP001')
                           and d.mg_type_code = '06' and d.mg_code = c.code and d.active = 'Y'));
