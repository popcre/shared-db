-- #4253: Contract tests for email and phone_no on coldlion.vendor
-- (popcre/designflow-data-syncing#356, step 3b.1; owner ruling 2026-12-24,
-- withdrawn §6.19, popcre/shared-db#8192).
-- All fixtures are synthetic (ZZTEST / @example.invalid / 555-01xx) and rolled back.

begin;

do $shape$
declare
  v_col text;
  v_type text;
  v_nullable text;
  v_comment text;
  v_declined text;
  v_role text;
  v_priv text;
begin
  foreach v_col in array array['email', 'phone_no'] loop
    select data_type, is_nullable into v_type, v_nullable
      from information_schema.columns
     where table_schema = 'coldlion'
       and table_name = 'vendor'
       and column_name = v_col;
    if v_type is distinct from 'text' or v_nullable is distinct from 'YES' then
      raise exception 'vendor contract FAILED: coldlion.vendor.% is (%, nullable=%), expected (text, YES)',
        v_col, coalesce(v_type, '<missing>'), coalesce(v_nullable, '<missing>');
    end if;

    select col_description('coldlion.vendor'::regclass, attnum) into v_comment
      from pg_attribute
     where attrelid = 'coldlion.vendor'::regclass
       and attname = v_col
       and not attisdropped;
    if v_comment is null or v_comment not like '%#8192%' or v_comment not like '%2026-12-24%' then
      raise exception 'vendor contract FAILED: coldlion.vendor.% comment missing #8192 / 2026-12-24 reference', v_col;
    end if;
  end loop;

  -- Every other declined /vendors field stays absent.
  select string_agg(column_name, ', ' order by column_name) into v_declined
    from information_schema.columns
   where table_schema = 'coldlion'
     and table_name = 'vendor'
     and column_name in (
       'address1','address2','address3','state','zip_code','fax_no',
       'pay_term_code','gl_code','separate_check','created_user','mod_user',
       'udf01','udf02','udf03','udf04','udf_date01','udf_date02'
     );
  if v_declined is not null then
    raise exception 'vendor contract FAILED: declined /vendors column(s) present: %', v_declined;
  end if;

  -- Closed-landing posture holds.
  if not (select relrowsecurity from pg_class where oid = 'coldlion.vendor'::regclass) then
    raise exception 'vendor contract FAILED: RLS is not enabled on coldlion.vendor';
  end if;
  if exists (select 1 from pg_policies where schemaname = 'coldlion' and tablename = 'vendor') then
    raise exception 'vendor contract FAILED: coldlion.vendor carries an RLS policy';
  end if;
  foreach v_role in array array['anon', 'authenticated'] loop
    foreach v_priv in array array['SELECT', 'INSERT', 'UPDATE', 'DELETE'] loop
      if has_table_privilege(v_role, 'coldlion.vendor', v_priv) then
        raise exception 'vendor contract FAILED: % holds % on coldlion.vendor', v_role, v_priv;
      end if;
    end loop;
  end loop;
  if exists (
    select 1
      from pg_class c
      cross join lateral aclexplode(coalesce(c.relacl, acldefault('r', c.relowner))) a
     where c.oid = 'coldlion.vendor'::regclass
       and a.grantee = 0
  ) then
    raise exception 'vendor contract FAILED: coldlion.vendor carries a grant to PUBLIC';
  end if;
  foreach v_priv in array array['SELECT', 'INSERT', 'UPDATE'] loop
    if not has_table_privilege('service_role', 'coldlion.vendor', v_priv) then
      raise exception 'vendor contract FAILED: service_role lacks % on coldlion.vendor', v_priv;
    end if;
  end loop;
end;
$shape$;

do $upsert$
declare
  v_run uuid;
  v_now constant timestamptz := now();
  v_hash constant text := repeat('e', 64);
  v_email text;
  v_phone text;
begin
  insert into coldlion.sync_run (endpoint, company_code, requested_by)
  values ('/vendors', 'ZZTEST', 'ZZTEST-4253') returning id into v_run;

  -- Seed vendor 1 with non-blank contact values.
  insert into coldlion.vendor (
    company_code, vendor_code, vendor_desc, email, phone_no,
    run_id, fetched_at, source_hash, first_seen_at, last_seen_at
  ) values (
    'ZZTEST', 'ZZV1', 'Synthetic Vendor One', 'zz-one@example.invalid', '555-0100',
    v_run, v_now, v_hash, v_now, v_now
  )
  on conflict (company_code, vendor_code) do update set
    vendor_desc = excluded.vendor_desc,
    email = coalesce(nullif(btrim(excluded.email), ''), coldlion.vendor.email),
    phone_no = coalesce(nullif(btrim(excluded.phone_no), ''), coldlion.vendor.phone_no),
    run_id = excluded.run_id,
    fetched_at = excluded.fetched_at,
    source_hash = excluded.source_hash,
    last_seen_at = excluded.last_seen_at;

  -- NULL email and empty phone must NOT erase stored values.
  insert into coldlion.vendor (
    company_code, vendor_code, vendor_desc, email, phone_no,
    run_id, fetched_at, source_hash, first_seen_at, last_seen_at
  ) values (
    'ZZTEST', 'ZZV1', 'Synthetic Vendor One', null, '',
    v_run, v_now, v_hash, v_now, v_now
  )
  on conflict (company_code, vendor_code) do update set
    vendor_desc = excluded.vendor_desc,
    email = coalesce(nullif(btrim(excluded.email), ''), coldlion.vendor.email),
    phone_no = coalesce(nullif(btrim(excluded.phone_no), ''), coldlion.vendor.phone_no),
    run_id = excluded.run_id,
    fetched_at = excluded.fetched_at,
    source_hash = excluded.source_hash,
    last_seen_at = excluded.last_seen_at;

  select email, phone_no into v_email, v_phone
    from coldlion.vendor where company_code = 'ZZTEST' and vendor_code = 'ZZV1';
  if v_email is distinct from 'zz-one@example.invalid' or v_phone is distinct from '555-0100' then
    raise exception 'vendor contract FAILED: null/empty erased stored contact values (got %, %)', v_email, v_phone;
  end if;

  -- Whitespace-only email and NULL phone must NOT erase stored values.
  insert into coldlion.vendor (
    company_code, vendor_code, vendor_desc, email, phone_no,
    run_id, fetched_at, source_hash, first_seen_at, last_seen_at
  ) values (
    'ZZTEST', 'ZZV1', 'Synthetic Vendor One', '   ', null,
    v_run, v_now, v_hash, v_now, v_now
  )
  on conflict (company_code, vendor_code) do update set
    vendor_desc = excluded.vendor_desc,
    email = coalesce(nullif(btrim(excluded.email), ''), coldlion.vendor.email),
    phone_no = coalesce(nullif(btrim(excluded.phone_no), ''), coldlion.vendor.phone_no),
    run_id = excluded.run_id,
    fetched_at = excluded.fetched_at,
    source_hash = excluded.source_hash,
    last_seen_at = excluded.last_seen_at;

  select email, phone_no into v_email, v_phone
    from coldlion.vendor where company_code = 'ZZTEST' and vendor_code = 'ZZV1';
  if v_email is distinct from 'zz-one@example.invalid' or v_phone is distinct from '555-0100' then
    raise exception 'vendor contract FAILED: whitespace/null erased stored contact values (got %, %)', v_email, v_phone;
  end if;

  -- New non-blank values DO update stored values.
  insert into coldlion.vendor (
    company_code, vendor_code, vendor_desc, email, phone_no,
    run_id, fetched_at, source_hash, first_seen_at, last_seen_at
  ) values (
    'ZZTEST', 'ZZV1', 'Synthetic Vendor One', 'zz-two@example.invalid', '555-0199',
    v_run, v_now, v_hash, v_now, v_now
  )
  on conflict (company_code, vendor_code) do update set
    vendor_desc = excluded.vendor_desc,
    email = coalesce(nullif(btrim(excluded.email), ''), coldlion.vendor.email),
    phone_no = coalesce(nullif(btrim(excluded.phone_no), ''), coldlion.vendor.phone_no),
    run_id = excluded.run_id,
    fetched_at = excluded.fetched_at,
    source_hash = excluded.source_hash,
    last_seen_at = excluded.last_seen_at;

  select email, phone_no into v_email, v_phone
    from coldlion.vendor where company_code = 'ZZTEST' and vendor_code = 'ZZV1';
  if v_email is distinct from 'zz-two@example.invalid' or v_phone is distinct from '555-0199' then
    raise exception 'vendor contract FAILED: non-blank update did not apply (got %, %)', v_email, v_phone;
  end if;

  -- Vendor 2 starts NULL, stays NULL on empty string, then populates cleanly.
  insert into coldlion.vendor (
    company_code, vendor_code, vendor_desc, email, phone_no,
    run_id, fetched_at, source_hash, first_seen_at, last_seen_at
  ) values (
    'ZZTEST', 'ZZV2', 'Synthetic Vendor Two', null, null,
    v_run, v_now, v_hash, v_now, v_now
  );

  insert into coldlion.vendor (
    company_code, vendor_code, vendor_desc, email, phone_no,
    run_id, fetched_at, source_hash, first_seen_at, last_seen_at
  ) values (
    'ZZTEST', 'ZZV2', 'Synthetic Vendor Two', '', '  ',
    v_run, v_now, v_hash, v_now, v_now
  )
  on conflict (company_code, vendor_code) do update set
    email = coalesce(nullif(btrim(excluded.email), ''), coldlion.vendor.email),
    phone_no = coalesce(nullif(btrim(excluded.phone_no), ''), coldlion.vendor.phone_no);

  select email, phone_no into v_email, v_phone
    from coldlion.vendor where company_code = 'ZZTEST' and vendor_code = 'ZZV2';
  if v_email is not null or v_phone is not null then
    raise exception 'vendor contract FAILED: blank upsert did not stay null (got %, %)', v_email, v_phone;
  end if;

  insert into coldlion.vendor (
    company_code, vendor_code, vendor_desc, email, phone_no,
    run_id, fetched_at, source_hash, first_seen_at, last_seen_at
  ) values (
    'ZZTEST', 'ZZV2', 'Synthetic Vendor Two', 'zz-three@example.invalid', '555-0155',
    v_run, v_now, v_hash, v_now, v_now
  )
  on conflict (company_code, vendor_code) do update set
    email = coalesce(nullif(btrim(excluded.email), ''), coldlion.vendor.email),
    phone_no = coalesce(nullif(btrim(excluded.phone_no), ''), coldlion.vendor.phone_no);

  select email, phone_no into v_email, v_phone
    from coldlion.vendor where company_code = 'ZZTEST' and vendor_code = 'ZZV2';
  if v_email is distinct from 'zz-three@example.invalid' or v_phone is distinct from '555-0155' then
    raise exception 'vendor contract FAILED: initial non-blank populate failed (got %, %)', v_email, v_phone;
  end if;
end;
$upsert$;

rollback;
