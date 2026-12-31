-- Contract test for 20261231013926_licensor_property_requests.sql (popcre/designflow-backend#1601).
-- Rollback-only. Every name and ID is invented; no licensed Property is named here.
begin;

create temp table seen (request_id int, division_code text, action text, mg_code text, note text) on commit drop;

-- Run the writer and keep its answer.
create function pg_temp.run(p_apply boolean default true) returns void language plpgsql as $$
begin
  delete from seen;
  insert into seen select * from plm.fulfil_property_requests(p_apply);
end $$;

create function pg_temp.expect(p_case text, p_request int, p_division text, p_action text, p_code text, p_note text default null)
returns void language plpgsql as $$
declare s record; d record;
begin
  select * into s from seen where request_id = p_request and division_code = p_division;
  if not found then raise exception '%: no row returned', p_case; end if;
  if s.action is distinct from p_action or s.mg_code is distinct from p_code
     or (p_note is null and s.note is not null) or (p_note is not null and coalesce(s.note, '') not like p_note) then
    raise exception '%: got % % "%", expected % % "%"', p_case, s.action, s.mg_code, s.note, p_action, p_code, p_note;
  end if;
  select arrival_state, arrived_mg_code, arrival_note, arrived_at into d from core."mgCodeRequestDivision"
   where request_id = p_request and division_id = case p_division when 'CW001' then 1 else 8 end;
  if (d.arrival_state, d.arrived_mg_code, d.arrival_note) is distinct from (s.action, s.mg_code, s.note)
     or (d.arrived_at is not null) <> (p_action = 'live') then
    raise exception '%: the request does not show what the writer returned: %', p_case, d;
  end if;
end $$;

create sequence pg_temp.mg start 900160000;
create function pg_temp.mg(p_div text, p_type text, p_code text, p_name text, p_parent int, p_on boolean, p_new boolean default true)
returns int language plpgsql as $$
declare v_id int := nextval('pg_temp.mg');
begin
  insert into dflow_prod."merchGroup"(mg_id, mg_code, mg_desc, "mgTypeCode", "modTime", "createdTime", "companyCode_fk", "divisionCode_fk", is_active, parent_id)
  overriding system value
  values (v_id, p_code, p_name, p_type,
          case when p_new then to_char((now() + interval '1 minute') at time zone 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') end,
          case when not p_new then '2020-01-01 08:00:00.000' end, 'EDGEHOME', p_div, p_on, p_parent);
  return v_id;
end $$;

create function pg_temp.req(p_id text, p_label text, p_divisions int[] default array[1], p_existing text default null,
  p_asked text default null, p_licensor text default 'L1601', p_source text default 'disney_opa', p_status int default 1)
returns int language plpgsql as $$
declare v_id int;
begin
  insert into core."mgCodeRequest"(created_by, status, request_kind)
  values (1, p_status, case when p_existing is null then 'property_add' else 'property_turn_on' end) returning id into v_id;
  insert into core."mgCodeRequestProperty"(request_id, submission_source, submission_property_id, site_property_name,
    licensor_code, existing_mg_code, rights_status)
  values (v_id, p_source, p_id, p_label, p_licensor, p_existing, 'allowed');
  insert into core."mgCodeRequestDivision"(request_id, division_id, arrival_state) select v_id, unnest(p_divisions), 'waiting';
  insert into core."mgCodeRequestCode"(request_id, mg_type, mg_code, requested_text, is_new) values (v_id, '06', p_asked, p_label, true);
  return v_id;
end $$;

create function pg_temp.licensor(p_code text) returns uuid language plpgsql as $$
declare v_id uuid;
begin
  select id into v_id from core.licensor where code = p_code;
  if v_id is null then
    insert into plm.licensing_write_authorization(backend_pid,transaction_id,target_table,write_kind,plan_id,plan_hash,actor,protected_columns,expires_at)
    values (pg_backend_pid(),txid_current(),'core.licensor','scrape_consolidation',gen_random_uuid(),repeat('1',64),'1601-contract',array['name','code','status'],clock_timestamp()+interval '1 minute');
    perform set_config('app.core_licensor_writer', 'mg05_feed', true);
    insert into core.licensor(name,code,status) values ('1601 Fixture '||p_code, p_code, 'active') returning id into v_id;
    perform set_config('app.core_licensor_writer', '', true);
  end if;
  return v_id;
end $$;

create function pg_temp.property(p_licensor uuid, p_name text, p_code text, p_id text default null) returns uuid language plpgsql as $$
declare v_id uuid;
begin
  insert into plm.licensing_write_authorization(backend_pid,transaction_id,target_table,write_kind,plan_id,plan_hash,actor,protected_columns,expires_at)
  values (pg_backend_pid(),txid_current(),'core.property','licensing_review_create',gen_random_uuid(),repeat('2',64),'1601-contract',array['licensor_id','name','code','status'],clock_timestamp()+interval '1 minute');
  insert into core.property(licensor_id,name,code,status,submission_source,submission_property_id)
  values (p_licensor,p_name,p_code,'potential',case when p_id is not null then 'disney_opa' end,p_id) returning id into v_id;
  return v_id;
end $$;

-- One decided OPA observation, on its own account scope so that fixtures do not make each other look withdrawn.
create function pg_temp.rights(p_property bigint, p_state text, p_time timestamptz, p_account text default null) returns void language plpgsql as $$
declare c uuid := gen_random_uuid(); n int := (p_state = 'compliant')::int;
begin
  insert into plm.opa_property_compliance_capture(
    compliance_capture_id,capture_key,capture_id,region_code,branch_code,line_of_business_id,product_type_code,template_id,workflow_id,
    account_scope_sha256,source_repository,source_commit_sha,source_manifest_sha256,compliant_file_sha256,show_all_file_sha256,
    paired_validation_sha256,evidence_reference,authentication_evidence_sha256,authenticated_at,capture_started_at,source_captured_at,
    expected_compliant_property_count,expected_show_all_property_count,expected_compliant_relationship_count,expected_show_all_relationship_count,
    observed_compliant_relationship_count,observed_show_all_relationship_count,duplicate_relationship_count,
    property_subset_verified,relationship_subset_verified,expected_membership_sha256,created_by)
  values (c,c::text,c::text,'north-america','disney',200,'standard',21,49,lpad(coalesce(p_account,p_property::text),64,'0'),'synthetic-repository',
    repeat('b',40),repeat('c',64),repeat('d',64),repeat('e',64),repeat('f',64),'synthetic-evidence',repeat('0',64),p_time,p_time,p_time,
    n,1,n,1,n,1,0,true,true,encode(extensions.digest(convert_to(p_property||':'||p_state,'UTF8'),'sha256'),'hex'),'synthetic-reviewer');
  insert into plm.opa_property_scope_membership(licensed_property_id,region_code,branch_code,line_of_business_id,product_type_code,
    template_id,workflow_id,capture_id,source_captured_at,approval_status,evidence_reference,evidence_sha256,approved_at,approved_by,
    compliance_status,compliance_capture_id)
  values (p_property,'north-america','disney',200,'standard',21,49,c::text,p_time,'approved','synthetic-evidence',repeat('1',64),
    clock_timestamp(),'synthetic-reviewer',p_state,c);
  perform plm.finalize_opa_property_compliance_capture(c,'synthetic-reviewer');
end $$;

do $test$
declare
  v_lic uuid := pg_temp.licensor('L1601');
  v_other uuid := pg_temp.licensor('L1602');
  l_cw int := pg_temp.mg('CW001','05','L1601','Fixture licensor',null,true);
  l_sp int := pg_temp.mg('SP001','05','L1601','Fixture licensor',null,true);
  o_cw int := pg_temp.mg('CW001','05','L1602','Other licensor',null,true);
  dy_cw int := pg_temp.mg('CW001','05','DY','Fixture',null,true);
  dy_sp int := pg_temp.mg('SP001','05','DY','Fixture',null,true);
  r1 int; r2 int; r3 int; v_id uuid; v_id2 uuid; v_row record; v_before text; v_after text; v_n int; v_mg int; v_path int;
begin
  insert into plm.opa_property(licensed_property_id, property_name)
  select 916010000 + g, format('ZZ Fixture Number %s', chr(64 + g)) from generate_series(1, 26) g;
  insert into plm.opa_property(licensed_property_id, property_name) values
    (916010101, 'ZZ Fixture – Capitals “One”'),
    (916010102, 'ZZ Fixture Shortened Name Of Some Length'),
    (916010103, 'ZZ Fixture Twin'), (916010104, 'ZZ Fixture Twin'),
    (916010105, 'ZZ Fixture 100%_''Quoted'''),
    (916010106, 'ZZ Fixture Sequel'), (916010107, 'ZZ Fixture Sequel 2');
  -- The arrival cases are about names and codes, so rights are granted for them.
  insert into core.property_rights_exception(submission_source, submission_property_id, licensor_code, authority, reference)
  select 'disney_opa', licensed_property_id::text, 'L1601', 'contract test', 'contract test'
    from plm.opa_property where licensed_property_id between 916010001 and 916010020 or licensed_property_id between 916010101 and 916010106;

  ---------------------------------------------------------------- requests
  r1 := pg_temp.req('916010001', 'ZZ Fixture Number A', array[1, 8], p_asked => 'ZQ');
  begin
    perform pg_temp.req('916010001', 'ZZ Fixture Number A', array[8]);
    raise exception 'open duplicate: a second request was accepted';
  exception when unique_violation then null; end;
  -- A rejected request holds nothing, and cannot be reopened over an open one.
  r2 := pg_temp.req('916010001', 'ZZ Fixture Number A', array[8], p_status => 3);
  begin
    update core."mgCodeRequest" set status = 2 where id = r2;
    raise exception 'open duplicate: a rejected request was reopened over an open one';
  exception when unique_violation then null; end;
  if (select request_kind from core."mgCodeRequest" where id = r1) <> 'property_add' then raise exception 'kind lost'; end if;
  begin
    insert into core."mgCodeRequest"(created_by, request_kind) values (1, 'other');
    raise exception 'unknown request kind accepted';
  exception when check_violation then null; end;

  ---------------------------------------------------------------- nothing arrived; then per division
  perform pg_temp.run();
  perform pg_temp.expect('nothing arrived', r1, 'CW001', 'waiting', null);
  -- ColdLion chose another code than the one suggested. An unrelated value already holds the suggested code.
  perform pg_temp.mg('CW001','06','ZQ','Unrelated Old Value',l_cw,true,false);
  v_mg := pg_temp.mg('CW001','06','ZA1','ZZ Fixture Number A',l_cw,true);
  perform pg_temp.run(false);
  perform pg_temp.run(null);  -- null means report only
  if (select action from seen where request_id = r1 and division_code = 'CW001') <> 'live' then raise exception 'report run does not foresee the link'; end if;
  if exists (select 1 from core.property where submission_property_id = '916010001')
     or (select arrival_state from core."mgCodeRequestDivision" where request_id = r1 and division_id = 1) <> 'waiting' then
    raise exception 'report run wrote something';
  end if;
  perform pg_temp.run();
  perform pg_temp.expect('per division: POP', r1, 'CW001', 'live', 'ZA1');
  perform pg_temp.expect('per division: Spruce', r1, 'SP001', 'waiting', null);
  select p.* into v_row from core.property p join core."mgCodeRequestProperty" q on q.property_id = p.id where q.request_id = r1;
  if v_row.licensor_id <> v_lic or v_row.code <> 'ZA1' or v_row.status::text <> 'active' or v_row.submission_source <> 'disney_opa'
     or v_row.submission_property_id <> '916010001' or v_row.submission_property_name <> 'ZZ Fixture Number A' then
    raise exception 'new Property is wrong: %', v_row;
  end if;
  if (select count(*) from core.property_site_path where property_id = v_row.id and is_current and licensor_site = 'disney_opa'
        and site_property_name = 'ZZ Fixture Number A' and site_property_id = '916010001') <> 1 then
    raise exception 'submission path missing';
  end if;
  -- Second run changes 0 rows.
  select md5(string_agg(t::text, '|' order by t::text)) into v_before from (
    select p::text t from core.property p union all select d::text from core."mgCodeRequestDivision" d
    union all select s::text from core.property_site_path s union all select q::text from core."mgCodeRequestProperty" q) x;
  perform pg_temp.run();
  select md5(string_agg(t::text, '|' order by t::text)) into v_after from (
    select p::text t from core.property p union all select d::text from core."mgCodeRequestDivision" d
    union all select s::text from core.property_site_path s union all select q::text from core."mgCodeRequestProperty" q) x;
  if v_before <> v_after or exists (select 1 from seen where request_id = r1 and division_code = 'CW001') then
    raise exception 'second run was not a no-op';
  end if;
  -- Spruce follows with the same code.
  perform pg_temp.mg('SP001','06','ZA1','ZZ Fixture Number A',l_sp,true);
  perform pg_temp.run();
  perform pg_temp.expect('Spruce follows', r1, 'SP001', 'live', 'ZA1');
  if (select count(*) from core.property where submission_property_id = '916010001') <> 1 then raise exception 'second row for one Property'; end if;
  -- Once live everywhere, the Property can be asked for again.
  update core."mgCodeRequest" set status = 2 where id = r2;
  update core."mgCodeRequest" set status = 3 where id = r2;

  ---------------------------------------------------------------- names
  r1 := pg_temp.req('916010101', 'ZZ Fixture – Capitals “One”');
  perform pg_temp.mg('CW001','06','ZB1','ZZ FIXTURE -  CAPITALS "ONE".',l_cw,true);
  perform pg_temp.run();
  perform pg_temp.expect('normalised match', r1, 'CW001', 'live', 'ZB1', '%differs only in capitals%');

  r1 := pg_temp.req('916010102', 'ZZ Fixture Shortened Name Of Some Length');
  v_mg := pg_temp.mg('CW001','06','ZC1','ZZ Fixture Shortened Name',null,false);
  perform pg_temp.run();
  perform pg_temp.expect('shortened name, hidden', r1, 'CW001', 'attention', 'ZC1', '%shortened%');
  update dflow_prod."merchGroup" set is_active = true, parent_id = l_cw where mg_id = v_mg;
  perform pg_temp.run();
  perform pg_temp.expect('shortened name, shown', r1, 'CW001', 'attention', 'ZC1', '%shortened%');
  update dflow_prod."merchGroup" set mg_desc = 'ZZ Fixture Shortned Name Of Some Length' where mg_id = v_mg;
  perform pg_temp.run();
  perform pg_temp.expect('misspelled name', r1, 'CW001', 'attention', 'ZC1', '%different name%');
  if exists (select 1 from core.property where submission_property_id = '916010102') then raise exception 'a wrong name was linked'; end if;
  -- ColdLion corrects the name.
  update dflow_prod."merchGroup" set mg_desc = 'ZZ Fixture Shortened Name Of Some Length' where mg_id = v_mg;
  perform pg_temp.run();
  perform pg_temp.expect('corrected name', r1, 'CW001', 'live', 'ZC1');

  -- A shorter name that is itself another Property on the site is that Property, not a shortened one.
  r1 := pg_temp.req('916010107', 'ZZ Fixture Sequel 2');
  perform pg_temp.mg('CW001','06','ZD1','ZZ Fixture Sequel',l_cw,true);
  perform pg_temp.run();
  perform pg_temp.expect('other film of the series', r1, 'CW001', 'waiting', null);

  ---------------------------------------------------------------- two candidates
  r1 := pg_temp.req('916010002', 'ZZ Fixture Number B');
  perform pg_temp.mg('CW001','06','ZE1','ZZ Fixture Number B',l_cw,true);
  perform pg_temp.mg('CW001','06','ZE2','ZZ Fixture Number B',l_cw,true);
  perform pg_temp.run();
  perform pg_temp.expect('two shown values', r1, 'CW001', 'attention', null, '%ZE1, ZE2%');
  r1 := pg_temp.req('916010003', 'ZZ Fixture Number C');
  v_mg := pg_temp.mg('CW001','06','ZF1','ZZ Fixture Number C',null,false);
  perform pg_temp.run();
  perform pg_temp.expect('arrived, not placed yet', r1, 'CW001', 'waiting', 'ZF1', '%not shown%');
  perform pg_temp.mg('CW001','06','ZF2','ZZ Fixture Number C',null,false);
  perform pg_temp.run();
  perform pg_temp.expect('two hidden values', r1, 'CW001', 'attention', null, '%ZF1, ZF2%');
  r1 := pg_temp.req('916010103', 'ZZ Fixture Twin');
  r2 := pg_temp.req('916010104', 'ZZ Fixture Twin');
  perform pg_temp.mg('CW001','06','ZG1','ZZ Fixture Twin',l_cw,true);
  perform pg_temp.run();
  perform pg_temp.expect('two requests, one name (1)', r1, 'CW001', 'attention', 'ZG1', '%same name%');
  perform pg_temp.expect('two requests, one name (2)', r2, 'CW001', 'attention', 'ZG1', '%same name%');

  ---------------------------------------------------------------- licensor
  r1 := pg_temp.req('916010004', 'ZZ Fixture Number D', array[1, 8], p_licensor => 'L1602');
  perform pg_temp.run();
  perform pg_temp.expect('licensor missing in Spruce', r1, 'SP001', 'attention', null, '%off or missing%');
  update dflow_prod."merchGroup" set is_active = false where mg_id = o_cw;
  perform pg_temp.mg('CW001','06','ZH1','ZZ Fixture Number D',o_cw,true);
  perform pg_temp.run();
  perform pg_temp.expect('inactive licensor', r1, 'CW001', 'attention', null, '%off or missing%');
  update dflow_prod."merchGroup" set is_active = true where mg_id = o_cw;
  r2 := pg_temp.req('916010005', 'ZZ Fixture Number E');
  perform pg_temp.mg('CW001','06','ZI1','ZZ Fixture Number E',o_cw,true);
  perform pg_temp.run();
  perform pg_temp.expect('under another licensor', r2, 'CW001', 'attention', 'ZI1', '%under licensor L1602%');

  ---------------------------------------------------------------- turning a code back on
  r1 := pg_temp.req('916010006', 'ZZ Fixture Number F', p_existing => 'ZJ1');
  v_id := pg_temp.property(v_lic, 'ZZ Old Spelling', 'ZJ1');
  v_mg := pg_temp.mg('CW001','06','ZJ1','ZZ Old Spelling',l_cw,false,false);
  perform pg_temp.run();
  perform pg_temp.expect('still off', r1, 'CW001', 'waiting', null);
  update dflow_prod."merchGroup" set is_active = true where mg_id = v_mg;
  perform pg_temp.run();
  perform pg_temp.expect('on, not renamed', r1, 'CW001', 'attention', 'ZJ1', '%not the licensor''s exact name%');
  update dflow_prod."merchGroup" set mg_desc = 'ZZ Fixture Number F' where mg_id = v_mg;
  perform pg_temp.run();
  perform pg_temp.expect('on and renamed', r1, 'CW001', 'live', 'ZJ1');
  -- A turn-on request is for one code: another code with the same name never completes it.
  r2 := pg_temp.req('916010019', 'ZZ Fixture Number S', p_existing => 'ZJ2');
  perform pg_temp.mg('CW001','06','ZJ2','ZZ Fixture Number S',l_cw,false,false);
  perform pg_temp.mg('CW001','06','ZJ3','ZZ Fixture Number S',l_cw,true);
  perform pg_temp.run();
  perform pg_temp.expect('other code turned on', r2, 'CW001', 'attention', 'ZJ3', '%request is for code ZJ2%');
  if (select property_id from core."mgCodeRequestProperty" where request_id = r1) <> v_id
     or (select status::text from core.property where id = v_id) <> 'active' then raise exception 'the existing row was not used'; end if;

  ---------------------------------------------------------------- link conflicts and rows without a code
  r1 := pg_temp.req('916010007', 'ZZ Fixture Number G');
  v_id := pg_temp.property(v_lic, 'ZZ Fixture Number G', 'ZK0', '916010007');
  perform pg_temp.mg('CW001','06','ZK1','ZZ Fixture Number G',l_cw,true);
  perform pg_temp.run();
  perform pg_temp.expect('link conflict', r1, 'CW001', 'attention', 'ZK1', '%already linked to code ZK0%');
  if exists (select 1 from core.property where licensor_id = v_lic and code = 'ZK1') then raise exception 'link conflict: something was written'; end if;

  -- The code already belongs to another Property of the licensor's site: that link must not move.
  r1 := pg_temp.req('916010020', 'ZZ Fixture Number T');
  v_id := pg_temp.property(v_lic, 'ZZ Fixture Number T', 'ZKA', '916010999');
  perform pg_temp.mg('CW001','06','ZKA','ZZ Fixture Number T',l_cw,true);
  perform pg_temp.run();
  perform pg_temp.expect('code conflict', r1, 'CW001', 'attention', 'ZKA', '%already linked to a different Property%');
  if (select submission_property_id from core.property where id = v_id) is distinct from '916010999' then raise exception 'code conflict: the link moved'; end if;

  r1 := pg_temp.req('916010008', 'ZZ Fixture Number H');
  v_id := pg_temp.property(v_lic, 'zz fixture number h', null, '916010008');
  perform pg_temp.mg('CW001','06','ZL1','ZZ Fixture Number H',l_cw,true);
  perform pg_temp.run();
  perform pg_temp.expect('site-only row adopted', r1, 'CW001', 'live', 'ZL1');
  if (select (code, name, status::text) from core.property where id = v_id) is distinct from ('ZL1'::text, 'ZZ Fixture Number H'::text, 'active'::text) then
    raise exception 'site-only row not adopted'; end if;

  -- Coded and site-only rows, the latter under another licensor: the link moves, nothing is deleted.
  r1 := pg_temp.req('916010009', 'ZZ Fixture Number I');
  v_id := pg_temp.property(v_other, 'ZZ Fixture Number I', null, '916010009');
  v_id2 := pg_temp.property(v_lic, 'ZZ Fixture Number I', 'ZM1');
  perform pg_temp.mg('CW001','06','ZM1','ZZ Fixture Number I',l_cw,true);
  perform pg_temp.run();
  perform pg_temp.expect('coded and site-only rows', r1, 'CW001', 'live', 'ZM1', '%left in place%');
  if (select submission_property_id from core.property where id = v_id2) is distinct from '916010009'
     or not exists (select 1 from core.property where id = v_id and submission_source is null and code is null) then
    raise exception 'the link did not move to the coded row'; end if;

  -- Found through the source record instead of the link.
  r1 := pg_temp.req('916010010', 'ZZ Fixture Number J');
  v_id := pg_temp.property(v_lic, 'ZZ Fixture Number J', null);
  insert into core.taxonomy_source_ref(entity_table, entity_id, source_system, source_table, source_id)
  values ('property', v_id, 'disney_opa', 'plm.opa_property', '916010010');
  perform pg_temp.mg('CW001','06','ZN1','ZZ Fixture Number J',l_cw,true);
  perform pg_temp.run();
  perform pg_temp.expect('site-only row by source record', r1, 'CW001', 'live', 'ZN1');
  if (select code from core.property where id = v_id) is distinct from 'ZN1' then raise exception 'source record ignored'; end if;

  -- A site with no path type links without a path.
  insert into plm.sesame_submission_property_option(option_key, exact_label, ordinal, source_field, source_captured_at)
  values ('zz-1601', 'ZZ Fixture Without Path', 916, 'synthetic', now());
  r1 := pg_temp.req('zz-1601', 'ZZ Fixture Without Path', p_source => 'sesame_submissions');
  perform pg_temp.mg('CW001','06','ZO1','ZZ Fixture Without Path',l_cw,true);
  perform pg_temp.run();
  perform pg_temp.expect('no path type', r1, 'CW001', 'live', 'ZO1');
  if exists (select 1 from core.property_site_path s join core."mgCodeRequestProperty" q on q.property_id = s.property_id where q.request_id = r1) then
    raise exception 'a path was invented'; end if;

  -- Only approved requests count.
  r1 := pg_temp.req('916010011', 'ZZ Fixture Number K', p_status => 2);
  r2 := pg_temp.req('916010012', 'ZZ Fixture Number L', p_status => 3);
  perform pg_temp.mg('CW001','06','ZP1','ZZ Fixture Number K',l_cw,true);
  perform pg_temp.mg('CW001','06','ZP2','ZZ Fixture Number L',l_cw,true);
  perform pg_temp.run();
  if exists (select 1 from seen where request_id in (r1, r2)) then raise exception 'a request that is not approved was handled'; end if;

  -- Every guarded write used up its one-time permission.
  if not exists (select 1 from plm.licensing_write_authorization where actor like 'plm.fulfil_property_requests%')
     or exists (select 1 from plm.licensing_write_authorization where actor like 'plm.fulfil_property_requests%' and consumed_at is null) then
    raise exception 'a guarded write left its authorization unused'; end if;

  ---------------------------------------------------------------- rights: exact ID, ended exception, old unknown
  insert into plm.opa_property_scope_membership(licensed_property_id,region_code,branch_code,line_of_business_id,product_type_code,
    template_id,workflow_id,capture_id,source_captured_at,approval_status,evidence_reference,evidence_sha256,approved_at,approved_by)
  select g,'north-america','disney',200,'standard',21,49,'zz-1601-legacy','2001-01-01','approved','synthetic',repeat('2',64),now(),'synthetic'
    from unnest(array[916010021, 916010022]) g;
  perform pg_temp.rights(916010022, 'compliant', '2002-01-01');       -- old unknown, newer compliant
  perform pg_temp.rights(916010024, 'non_compliant', '2002-01-01');
  perform pg_temp.rights(916010024, 'compliant', '2003-01-01', '77');  -- another account: never borrowed
  if (select rights_status from plm.submission_property_rights('disney_opa', '916010024')) <> 'blocked' then
    raise exception 'rights were borrowed from another account'; end if;
  perform pg_temp.rights(916010106, 'non_compliant', '2002-01-01');
  perform pg_temp.rights(916010107, 'non_compliant', '2002-01-01');
  perform pg_temp.rights(916010023, 'compliant', '2002-01-01');
  perform pg_temp.rights(916010023, 'non_compliant', '2003-01-01');
  if (select rights_status || rights_exception::text from plm.submission_property_rights('disney_opa', '916010106')) <> 'allowedtrue'
     or (select rights_status || rights_exception::text from plm.submission_property_rights('disney_opa', '916010107')) <> 'blockedfalse'
     or (select rights_status from plm.submission_property_rights('warner_product_catalogue', '916010106')) <> 'not_checked' then
    raise exception 'an exception reached beyond its exact source and ID'; end if;
  if (select rights_status from plm.submission_property_rights('disney_opa', '916010021')) <> 'blocked'
     or (select rights_reason from plm.submission_property_rights('disney_opa', '916010021')) <> 'No current rights evidence'
     or (select rights_status from plm.submission_property_rights('disney_opa', '916010022')) <> 'allowed'
     or (select rights_status from plm.submission_property_rights('disney_opa', '916010023')) <> 'blocked'
     or (select rights_status from plm.submission_property_rights('disney_opa', 'x''; drop')) <> 'blocked' then
    raise exception 'the newest decided observation did not rule'; end if;
  update core.property_rights_exception set ended_at = now() - interval '1 second' where submission_property_id = '916010106';
  if (select rights_status from plm.submission_property_rights('disney_opa', '916010106')) <> 'blocked' then raise exception 'ended exception still allows'; end if;
  perform pg_temp.rights(916010106, 'compliant', '2004-01-01');
  if (select rights_status || rights_exception::text from plm.submission_property_rights('disney_opa', '916010106')) <> 'allowedfalse' then
    raise exception 'ended exception hides newer rights'; end if;
  -- Rights lost between approval and arrival.
  r1 := pg_temp.req('916010023', 'ZZ Fixture Number W');
  perform pg_temp.mg('CW001','06','ZR1','ZZ Fixture Number W',l_cw,true);
  perform pg_temp.run();
  perform pg_temp.expect('rights lost', r1, 'CW001', 'attention', 'ZR1', 'Not linked.%');
  if exists (select 1 from core.property where code = 'ZR1') then raise exception 'linked without rights'; end if;
  if (select count(*) from core.property_rights_exception where reference = 'popcre/designflow-backend#1601'
        and submission_property_id in ('1159097310', '1159097350', '1159097351') and licensor_code = 'DY' and ended_at is null) <> 3
     or (select count(*) from core.property_rights_exception where reference = 'popcre/designflow-backend#1601') <> 3 then
    raise exception 'the owner exceptions are not exactly three'; end if;

  ---------------------------------------------------------------- reader
  insert into plm.opa_property_studio_resolution(licensed_property_id, studio_code, resolution_status, provenance_type, provenance_reference, resolution_reason, resolved_by)
  select g, 'disney', 'canonical', 'owner_reviewed_resolution', 'synthetic', 'synthetic', 'synthetic'
    from unnest(array[916010022, 916010024, 916010025, 916010026]) g;
  insert into plm.opa_property_studio_resolution(licensed_property_id, studio_code, resolution_status, provenance_type, provenance_reference, resolution_reason, resolved_by)
  values (916010021, null, 'unresolved', 'owner_reviewed_resolution', 'synthetic', 'synthetic', 'synthetic');

  -- V: on in both by name alone. X: off in POP, missing in Spruce. Y: linked code whose ColdLion name differs. Z: nowhere.
  perform pg_temp.mg('CW001','06','ZV1','ZZ FIXTURE NUMBER V',dy_cw,true);
  perform pg_temp.mg('SP001','06','ZV1','ZZ FIXTURE NUMBER V',dy_sp,true);
  perform pg_temp.mg('CW001','06','ZX1','ZZ Fixture Number X',dy_cw,false);
  perform pg_temp.property(pg_temp.licensor('DY'), 'ZZ Another Spelling', 'ZY1', '916010025');
  perform pg_temp.mg('CW001','06','ZY1','ZZ Another Spelling',dy_cw,true);
  -- An old switched-off row beside the shown one is not "off", and another licensor's code of that name is not ours.
  perform pg_temp.mg('CW001','06','ZY1','ZZ Another Spelling',null,false);
  perform pg_temp.mg('CW001','06','ZZ1','ZZ Fixture Number Z',l_cw,true);

  select * into v_row from api.requestable_submission_properties(p_submission_source => 'disney_opa', p_submission_property_id => '916010022');
  if v_row.state <> 'on' or v_row.existing_mg_code <> 'ZV1' or v_row.licensor_code <> 'DY' or v_row.rights_status <> 'allowed'
     or v_row.site_property_name <> 'ZZ Fixture Number V' then raise exception 'reader on: %', v_row; end if;
  select * into v_row from api.requestable_submission_properties(p_submission_source => 'disney_opa', p_submission_property_id => '916010024');
  if v_row.state <> 'off' or v_row.existing_mg_code <> 'ZX1' or v_row.divisions <>
     '[{"division_code":"CW001","division_id":1,"state":"off","mg_code":"ZX1","mg_name":"ZZ Fixture Number X"},{"division_code":"SP001","division_id":8,"state":"not_in_coldlion","mg_code":null,"mg_name":null}]'::jsonb then
    raise exception 'reader off: %', v_row; end if;
  select * into v_row from api.requestable_submission_properties(p_submission_source => 'disney_opa', p_submission_property_id => '916010025');
  if v_row.state <> 'not_in_coldlion' or v_row.existing_mg_code <> 'ZY1' or v_row.divisions #>> '{0,state}' <> 'on' then
    raise exception 'reader linked code, POP only: %', v_row; end if;
  select * into v_row from api.requestable_submission_properties(p_submission_source => 'disney_opa', p_submission_property_id => '916010026');
  if v_row.state <> 'not_in_coldlion' or v_row.existing_mg_code is not null then raise exception 'reader not in ColdLion: %', v_row; end if;
  select * into v_row from api.requestable_submission_properties(p_submission_source => 'disney_opa', p_submission_property_id => '916010021');
  if v_row.licensor_code is not null or v_row.rights_reason not like 'Licensor not settled%' then raise exception 'reader unresolved studio: %', v_row; end if;
  if not exists (select 1 from api.requestable_submission_properties('DY', 'zz fixture number u') where submission_property_id = '916010021')
     or exists (select 1 from api.requestable_submission_properties('WB', 'zz fixture number u')) then
    raise exception 'an unsettled licensor must be visible to a Disney search only'; end if;
  if exists (select 1 from api.requestable_submission_properties(p_submission_source => 'warner_product_catalogue', p_submission_property_id => '916010022')) then
    raise exception 'reader found an ID under another source'; end if;

  ---------------------------------------------------------------- search text is text
  if (select array_agg(submission_property_id) from api.requestable_submission_properties(null, '100%_''quoted''')) is distinct from array['916010105']
     or (select count(*) from api.requestable_submission_properties(null, 'zz fixture %')) <> 0
     or (select count(*) from api.requestable_submission_properties(null, 'zz_fixture')) <> 0
     or (select count(*) from api.requestable_submission_properties(null, '...')) <> 0
     or (select count(*) from api.requestable_submission_properties(null, $x$'; drop table core."mgCodeRequest"; --$x$)) <> 0
     or (select count(*) from api.requestable_submission_properties(null, repeat('zz fixture ', 1000))) <> 0 then
    raise exception 'search text was not treated as text'; end if;
  insert into plm.opa_property(licensed_property_id, property_name)
  select 916011000 + g, 'ZZ Bulk Fixture ' || g from generate_series(1, 60) g;
  if (select count(*) from api.requestable_submission_properties(null, 'zz bulk', 100000)) <> 50
     or (select count(*) from api.requestable_submission_properties(null, 'zz bulk', 0)) <> 1
     or (select count(*) from api.requestable_submission_properties(null, 'zz bulk', null)) <> 50 then
    raise exception 'the limit is not capped at 50'; end if;

  ---------------------------------------------------------------- off list
  perform pg_temp.mg('CW001','06','ZW1','ZZ Never Placed Proven',null,false);
  perform pg_temp.property(pg_temp.licensor('DY'), 'ZZ Never Placed Proven', 'ZW1');
  perform pg_temp.mg('CW001','06','ZW2','ZZ Never Placed Unproven',null,false);
  perform pg_temp.mg('CW001','06','ZW3','ZZ Never Placed Shared Code',null,false);
  perform pg_temp.property(pg_temp.licensor('DY'), 'ZZ Never Placed Shared Code', 'ZW3');
  perform pg_temp.property(v_lic, 'ZZ Never Placed Shared Code', 'ZW3');
  perform pg_temp.mg('CW001','06','ZW4','ZZ Code Reused For Something Else',null,false);
  perform pg_temp.property(pg_temp.licensor('DY'), 'ZZ Never Placed Other Name', 'ZW4');
  -- Codes are unique only within a licensor: a code that is on under another licensor stays requestable here.
  perform pg_temp.mg('CW001','06','ZW5','ZZ Same Code Other Licensor',dy_cw,false);
  perform pg_temp.mg('CW001','06','ZW5','ZZ Something Else',l_cw,true);
  if (select array_agg(mg_code || division_id order by mg_code) from api.off_licensor_properties('DY') where mg_code like 'Z__' and mg_name like 'ZZ %')
     is distinct from array['ZW11', 'ZW51', 'ZX11'] then
    raise exception 'off list: %', (select array_agg(o::text) from api.off_licensor_properties('DY') o where mg_name like 'ZZ %'); end if;
end
$test$;

---------------------------------------------------------------- privileges
do $priv$
declare
  f text; t text; r text; v_backend boolean; v_sync boolean;
begin
  foreach r in array array['anon', 'authenticated'] loop
    foreach f in array array['api.requestable_submission_properties(text,text,integer,text,text)', 'api.off_licensor_properties(text)',
      'plm.fulfil_property_requests(boolean)', 'plm.submission_property_rights(text,text)', 'plm.submission_property_choices(text,text)',
      'plm.licensed_property_codes()', 'plm.property_name_key(text)', 'core.guard_open_property_request()'] loop
      if has_function_privilege(r, f, 'execute') then raise exception '% can execute %', r, f; end if;
    end loop;
    foreach t in array array['core."mgCodeRequestProperty"', 'core.property_rights_exception', 'core."mgCodeRequest"', 'core."mgCodeRequestDivision"'] loop
      if has_table_privilege(r, t, 'select, insert, update, delete, truncate') then raise exception '% has access to %', r, t; end if;
    end loop;
  end loop;

  -- The grants are conditional on these logins. An empty replay may create them after the migration ran.
  v_backend := exists (select 1 from pg_roles where rolname = 'designflow_prod_backend_grants');
  v_sync := exists (select 1 from pg_roles where rolname = 'designflow_prod_data_sync_grants');
  if v_backend and has_table_privilege('designflow_prod_backend_grants', 'core."mgCodeRequestProperty"', 'select') then
    if not has_function_privilege('designflow_prod_backend_grants', 'api.requestable_submission_properties(text,text,integer,text,text)', 'execute')
       or not has_function_privilege('designflow_prod_backend_grants', 'api.off_licensor_properties(text)', 'execute')
       or not has_table_privilege('designflow_prod_backend_grants', 'core."mgCodeRequestProperty"', 'insert')
       or has_table_privilege('designflow_prod_backend_grants', 'core."mgCodeRequestProperty"', 'delete')
       or has_table_privilege('designflow_prod_backend_grants', 'core.property_rights_exception', 'insert, update, delete')
       or has_function_privilege('designflow_prod_backend_grants', 'plm.fulfil_property_requests(boolean)', 'execute') then
      raise exception 'backend privileges are wrong'; end if;
  end if;
  if v_sync and has_table_privilege('designflow_prod_data_sync_grants', 'core."mgCodeRequestProperty"', 'select') then
    if not has_function_privilege('designflow_prod_data_sync_grants', 'plm.fulfil_property_requests(boolean)', 'execute')
       or has_table_privilege('designflow_prod_data_sync_grants', 'core."mgCodeRequestProperty"', 'insert, update, delete') then
      raise exception 'data-sync privileges are wrong'; end if;
  end if;
end
$priv$;

rollback;
