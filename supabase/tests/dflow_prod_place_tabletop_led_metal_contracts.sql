-- CI wraps this test in a transaction. Runs the #118 Metal placement against an isolated pg_temp fixture.
-- Source: docs/business-rules/merchandise-and-product-taxonomy.md (MG02 -> MG03 parent-child tree).
\set migration `sed '/^--/d' supabase/migrations/20261230205529_dflow_prod_place_tabletop_led_metal_118.sql`
select set_config('test.metal_migration', replace(:'migration', 'dflow_prod.', 'pg_temp.'), true) as migration_sql
\gset

create temp table "merchGroup" (
  mg_id int primary key, mg_code varchar, mg_desc varchar, "mgTypeCode" varchar,
  "modTime" varchar, "modUser" varchar, "companyCode_fk" varchar, "divisionCode_fk" varchar,
  is_active boolean, parent_id int, "mgCode2" varchar(20), "mgCategory" varchar(20)
);

do $test$
declare
  scenario record;
  message text;
  before_rows text;
begin
  -- No pinned row at all (preview): skipped without error.
  execute current_setting('test.metal_migration');

  -- Exclusion cases: each breaks one guard, must refuse, and must leave every row as it was.
  for scenario in
    select * from (values
      ('parent off',      'update pg_temp."merchGroup" set is_active = false where mg_id = 2518',            '%parent 2518 is no longer active%'),
      ('grandparent off', 'update pg_temp."merchGroup" set is_active = false where mg_id = 2467',            '%parent 2518 is no longer active%'),
      ('duplicate name',  'update pg_temp."merchGroup" set mg_desc = ''metal '' where mg_id = 6060',         '%already has an S2 or Metal child%'),
      ('placed elsewhere','insert into pg_temp."merchGroup" values (7000, ''S2'', ''Metal'', ''03'', ''t'', ''x'', ''EDGEHOME'', ''CW001'', true, 2468, ''S'', ''Tabletop'')', '%already placed under another parent%'),
      ('already placed',  'update pg_temp."merchGroup" set parent_id = 3099 where mg_id = 6062',             '%expected 1 placed row, got 0%'),
      ('other division',  'update pg_temp."merchGroup" set "divisionCode_fk" = ''SP001'' where mg_id = 6062', '%expected 1 placed row, got 0%'),
      ('code renamed',    'update pg_temp."merchGroup" set mg_desc = ''Wood'' where mg_id = 6062',           '%expected 1 placed row, got 0%'),
      ('target missing',  'delete from pg_temp."merchGroup" where mg_id = 6062',                             '%only 2 of 3 pinned rows%'),
      ('clean',           'select 1',                                                                        null)
    ) v(label, change, expected)
  loop
    delete from pg_temp."merchGroup";
    insert into pg_temp."merchGroup" values
      (2467, 'F',  'Block',            '01', 't', 'Import',           'EDGEHOME', 'CW001', true,  null, 'F', 'Tabletop'),
      (2518, 'E2', 'LED',              '02', 't', 'BRivera',          'EDGEHOME', 'CW001', true,  2467, 'E', 'Tabletop'),
      (3099, 'M1', 'MDF',              '03', 't', 'BRivera',          'EDGEHOME', 'CW001', true,  2518, 'M', 'Tabletop'),
      (6060, 'S1', 'Paint stroke',     '03', 't', 'JSeguine',         'EDGEHOME', 'CW001', true,  2518, 'S', 'Tabletop'),
      (6062, 'S2', 'Metal',            '03', 't', 'coldlion-webhook', 'EDGEHOME', 'CW001', false, null, 'S', 'Tabletop'),
      (6066, 'N7', 'Specialty Fabric', '03', 't', 'coldlion-webhook', 'EDGEHOME', 'SP001', false, null, 'N', 'Workspace');
    execute scenario.change;
    select string_agg(m::text, '|' order by mg_id) into before_rows
      from pg_temp."merchGroup" m
     where scenario.expected is not null or mg_id <> 6062;

    message := null;
    begin
      execute current_setting('test.metal_migration');
    exception when raise_exception then
      message := sqlerrm;
    end;

    if (scenario.expected is null and message is not null)
       or (scenario.expected is not null and (message is null or message not like scenario.expected)) then
      raise exception 'case "%": expected %, got %', scenario.label, scenario.expected, message;
    end if;
    if before_rows is distinct from (
      select string_agg(m::text, '|' order by mg_id)
        from pg_temp."merchGroup" m
       where scenario.expected is not null or mg_id <> 6062
    ) then
      raise exception 'case "%": a row changed that must not', scenario.label;
    end if;
  end loop;

  -- Inclusion case: the clean run (last) placed exactly row 6062.
  if not exists (
    select 1 from pg_temp."merchGroup"
     where mg_id = 6062 and parent_id = 2518 and is_active is true
       and "modUser" = 'claude-mg-118-metal-20261230'
  ) then
    raise exception 'row 6062 was not placed under 2518';
  end if;
end
$test$;
