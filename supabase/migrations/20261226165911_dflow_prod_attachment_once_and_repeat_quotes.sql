-- One item, one file, one row: DesignFlow attachments and exact repeat quotes (popcre/shared-db#8170).
-- derived-from: none
--
-- DesignFlow saves with "find, then create" and nothing in the database backs it, so two saves at
-- once can both insert. Production, December 25, 2026, counts only:
--
--   itemAttachment  141 groups repeat the audit's key (item, division, company, display name,
--     resource). 135 are different files, so that key is wrong. The rule is: one item holds one file
--     once under one display name, for one company code and one comment. The company code stays in
--     because 208 files are stored once with a code and once without. Neither a missing company code
--     nor a missing comment escapes the rule (NULLS NOT DISTINCT). The resource id is not in the key.
--     Six files break it, two rows each, differing only in save time and in an empty or missing color
--     code. The first row of each stays.
--   RFQVendor       326 groups repeat item and factory. A factory may quote one item more than once
--     when price, quantity or terms differ (docs/business-rules/rfq-pricing.md, "Duplicate factory
--     rule"), so NO unique rule on item and factory is added. A row that equals another in every
--     column except its own id is not an alternative offer: 307 such rows go, the first of each stays.
--     Only rows up to the last audited one are looked at. Quotes without an item are left alone.
--
-- No table, column or note points at a removed row, so there is nothing to re-point. Every removed
-- row is kept whole in archive, next to the id of the row that stayed.
--
-- Rollback: drop the index and insert the archived rows back (overriding system value).
begin;
set local lock_timeout = '5s';
set local statement_timeout = '2min';

-- Hold writers, not readers, from the copy until the rule is in place.
lock table dflow_prod."RFQVendor", dflow_prod."itemAttachment" in share row exclusive mode;

create table archive."itemAttachment_repeats_8170" as
select t.*, r.kept_id, now() as archived_at
  from (select a.item_attachment_id as id,
               first_value(a.item_attachment_id) over (
                 partition by a.item_num_id_fk, coalesce(a."item_attachment_colorCode", ''),
                              to_jsonb(a) - array['item_attachment_id', 'item_attachment_createdTime',
                                                  'item_attachment_modTime', 'item_attachment_colorCode']
                 order by a.item_attachment_id) as kept_id
          from dflow_prod."itemAttachment" a) r
  join dflow_prod."itemAttachment" t on t.item_attachment_id = r.id
 where r.id <> r.kept_id;

create table archive."RFQVendor_repeats_8170" as
select t.*, r.kept_id, now() as archived_at
  from (select q."RFQVendor_id" as id,
               first_value(q."RFQVendor_id") over (
                 partition by q."RFQitem_id_fk", q.vendor_id_fk, to_jsonb(q) - 'RFQVendor_id'
                 order by q."RFQVendor_id") as kept_id
          from dflow_prod."RFQVendor" q
         where q."RFQitem_id_fk" is not null
           and q.vendor_id_fk is not null
           and q."RFQVendor_id" <= 38275) r
  join dflow_prod."RFQVendor" t on t."RFQVendor_id" = r.id
 where r.id <> r.kept_id;

alter table archive."itemAttachment_repeats_8170" add primary key (item_attachment_id);
alter table archive."RFQVendor_repeats_8170" add primary key ("RFQVendor_id");

revoke all on archive."itemAttachment_repeats_8170", archive."RFQVendor_repeats_8170"
  from public, anon, authenticated, service_role;
grant select on archive."itemAttachment_repeats_8170", archive."RFQVendor_repeats_8170"
  to ai_readonly_reader;
comment on table archive."itemAttachment_repeats_8170" is
  'DesignFlow item attachments removed because the same file was stored twice on one item (#8170). kept_id is the row that stayed.';
comment on table archive."RFQVendor_repeats_8170" is
  'DesignFlow factory quotes removed because they equalled another quote in every column except the id (#8170). kept_id is the row that stayed.';

delete from dflow_prod."itemAttachment" t
 using archive."itemAttachment_repeats_8170" a
 where t.item_attachment_id = a.item_attachment_id;

delete from dflow_prod."RFQVendor" t
 using archive."RFQVendor_repeats_8170" a
 where t."RFQVendor_id" = a."RFQVendor_id";

-- Stops the whole change if any repeat is left. The table is 6 MB, so the build is brief; the
-- migration runner is transactional, so CONCURRENTLY is not available.
create unique index "itemAttachment_one_file_once_uidx"
  on dflow_prod."itemAttachment"
     (item_num_id_fk, attachment_display_name, attachment_link, "companyCode_name", comment_id)
  nulls not distinct;

comment on index dflow_prod."itemAttachment_one_file_once_uidx" is
  'One item holds one file once under one display name, per company code and comment; missing values count as equal (#8170).';

commit;
