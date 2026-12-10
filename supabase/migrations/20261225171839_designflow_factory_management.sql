-- Work issue: popcre/shared-db#7607. Application: popcre/designflow-frontend#817.
-- derived-from: 20261029041610
begin;

create table plm.factory_management_profile (
  factory_id uuid primary key references core.factory (id) on delete cascade,
  local_name text check (char_length(local_name) <= 250),
  capabilities text check (char_length(capabilities) <= 4000),
  capacity_units integer check (capacity_units >= 0),
  capacity_period text check (capacity_period in ('week', 'month', 'year')),
  minimum_order_units integer check (minimum_order_units >= 0),
  lead_time_days integer check (lead_time_days >= 0),
  payment_terms text check (char_length(payment_terms) <= 500),
  shipping_terms text check (char_length(shipping_terms) <= 500),
  updated_at timestamptz not null default now(),
  check ((capacity_units is null) = (capacity_period is null))
);

create table plm.factory_compliance_document (
  id uuid primary key default gen_random_uuid(),
  factory_id uuid not null references core.factory (id) on delete cascade,
  kind text not null check (kind in ('audit', 'certificate')),
  title text not null check (char_length(btrim(title)) between 1 and 250),
  issuer text check (char_length(issuer) <= 250),
  result text check (char_length(result) <= 1000),
  reference_number text check (char_length(reference_number) <= 150),
  issued_on date,
  expires_on date,
  document_url text check (char_length(document_url) <= 2048 and document_url like 'https://%'),
  renewal_owner text check (char_length(renewal_owner) <= 120),
  updated_at timestamptz not null default now(),
  check (issued_on is null or expires_on is null or expires_on >= issued_on)
);

create index factory_compliance_document_factory_id_idx
  on plm.factory_compliance_document (factory_id, expires_on);

alter table plm.factory_management_profile enable row level security;
alter table plm.factory_compliance_document enable row level security;

-- Backend-only projection. The owner resolves protected shared business rows;
-- the staff API enforces the individual application role. No browser role can read it.
create view plm.designflow_factory_directory
  with (security_invoker = false, security_barrier = true) as
select f.id,
       f.code,
       f.name as legal_name,
       f.display_name as nickname,
       f.trade_name,
       profile.local_name,
       f.party_type,
       f.country,
       f.status::text as status,
       f.orders_completed,
       f.orders_with_problem,
       coalesce(ids.legacy_ids, '{}'::integer[]) as legacy_ids,
       coalesce(categories.names, '{}'::text[]) as product_categories,
       coalesce(relationships.companies, '[]'::jsonb) as related_companies
from core.factory f
left join plm.factory_management_profile profile on profile.factory_id = f.id
left join lateral (
  select
    array_agg(distinct case
      when s.source_system in ('designflow_plm','designflow') and s.source_table = 'Factory'
        and s.source_id ~ '^[0-9]{1,9}$' then s.source_id::integer end)
      filter (where s.source_system in ('designflow_plm','designflow') and s.source_table = 'Factory'
        and s.source_id ~ '^[0-9]{1,9}$') as legacy_ids
  from core.factory_source_ref s
  where s.factory_id = f.id
) ids on true
left join lateral (
  select array_agg(pc.name order by category.rank, pc.name) as names
  from core.factory_product_category category
  join core.product_category pc on pc.id = category.product_category_id
  where category.factory_id = f.id
) categories on true
left join lateral (
  select jsonb_agg(jsonb_build_object('id', related.id, 'name', related.name, 'relationship', link.relationship)
    order by related.name, related.id) as companies
  from (
    select r.factory_id as related_id, 'production_site' as relationship
    from core.factory_representation r where r.trading_company_id = f.id
    union all
    select r.trading_company_id, 'trading_company'
    from core.factory_representation r where r.factory_id = f.id
  ) link
  join core.factory related on related.id = link.related_id
) relationships on true;

-- Show recorded dates as recorded. The API does not infer performance from missing dates.
create function plm.designflow_factory_order_history(p_factory_id uuid)
returns table (
  order_number text,
  order_date date,
  planned_ship_date date,
  actual_ship_date date
)
language sql
stable
security definer
set search_path = ''
as $function$
  select distinct
         h."prodOrderNo"::text,
         h."prodOrderDate"::date,
         h."origShipDate"::date,
         h.actual_etd::date
  from plm."ProdOrderHeader" h
  where h."prodOrderNo" is not null
    and h."vendorCode" in (
      select s.source_code
      from core.factory_source_ref s
      where s.factory_id = p_factory_id and s.source_system = 'coldlion'
        and nullif(btrim(s.source_code), '') is not null
    )
  order by 2 desc nulls last, 1 desc
  limit 50
$function$;

revoke all on plm.designflow_factory_directory from public, anon, authenticated;
revoke all on function plm.designflow_factory_order_history(uuid) from public, anon, authenticated;
revoke all on plm.factory_management_profile, plm.factory_compliance_document from public, anon, authenticated;

do $grants$
begin
  if exists (select 1 from pg_roles where rolname = 'designflow_prod_backend_grants') then
    grant select on plm.designflow_factory_directory to designflow_prod_backend_grants;
    grant execute on function plm.designflow_factory_order_history(uuid) to designflow_prod_backend_grants;
    grant select, insert, update on plm.factory_management_profile, plm.factory_compliance_document
      to designflow_prod_backend_grants;
    create policy factory_management_backend_read on plm.factory_management_profile
      for select to designflow_prod_backend_grants using (true);
    create policy factory_management_backend_insert on plm.factory_management_profile
      for insert to designflow_prod_backend_grants with check (true);
    create policy factory_management_backend_update on plm.factory_management_profile
      for update to designflow_prod_backend_grants using (true) with check (true);
    create policy factory_compliance_backend_read on plm.factory_compliance_document
      for select to designflow_prod_backend_grants using (true);
    create policy factory_compliance_backend_insert on plm.factory_compliance_document
      for insert to designflow_prod_backend_grants with check (true);
    create policy factory_compliance_backend_update on plm.factory_compliance_document
      for update to designflow_prod_backend_grants using (true) with check (true);
  end if;
end;
$grants$;

commit;
