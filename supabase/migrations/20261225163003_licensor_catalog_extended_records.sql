-- #7496. Source packet records are supplied at runtime by the locked migration
-- workflow. A scoped observation retains the source report without replacing
-- a published catalog or granting it authority over canonical identities.
create table plm.licensor_catalog_delta_record_batch (
  source_checksum text primary key check (source_checksum ~ '^[0-9a-f]{64}$'),
  source_revision text not null check (source_revision ~ '^[0-9a-f]{40}$'),
  source_family text not null check (source_family ~ '^[a-z][a-z0-9_]{1,95}$'),
  disposition text not null check (btrim(disposition) <> ''),
  source_artifacts jsonb not null check (jsonb_typeof(source_artifacts) = 'array'),
  imported_at timestamptz not null default now()
);

create table plm.licensor_catalog_delta_record (
  source_checksum text not null
    references plm.licensor_catalog_delta_record_batch (source_checksum),
  section text not null check (section ~ '^[a-z][a-z0-9_]{1,95}$'),
  source_position integer not null check (source_position > 0),
  observation jsonb not null check (jsonb_typeof(observation) = 'object'),
  primary key (source_checksum, section, source_position)
);

alter table plm.licensor_catalog_delta_record_batch enable row level security;
alter table plm.licensor_catalog_delta_record enable row level security;

revoke all on plm.licensor_catalog_delta_record_batch, plm.licensor_catalog_delta_record
  from public, anon, authenticated, service_role;
grant select on plm.licensor_catalog_delta_record_batch, plm.licensor_catalog_delta_record
  to service_role;
