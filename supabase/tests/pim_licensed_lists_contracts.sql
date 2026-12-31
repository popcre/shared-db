-- Contract test for the PopPIM Licensed lists (#7214). Rule:
-- docs/business-rules/product-development-workflow.md, "PopPIM Licensed lists - step order".
-- Included: a legal move works, a SKU can be added. Excluded: skipping a step, going
-- back too far, joining early, another person undoing a move, retired items, viewers.
-- All values are invented and every change is rolled back.

begin;

create function pg_temp.expect_refusal(p_sql text, p_message text) returns void
language plpgsql as $$
begin
  begin
    execute p_sql;
  exception when others then
    if sqlerrm <> p_message then
      raise exception 'expected %, got % from: %', p_message, sqlerrm, p_sql;
    end if;
    return;
  end;
  raise exception 'expected % but it was allowed: %', p_message, p_sql;
end;
$$;

do $$
declare
  v_runner text := current_user;
  v_a_auth uuid := gen_random_uuid();
  v_b_auth uuid := gen_random_uuid();
  v_a uuid;
  v_b uuid;
  v_flow uuid;
  v_lm uuid;
  v_ss uuid;
  v_project uuid := gen_random_uuid();
  v_other_project uuid := gen_random_uuid();
  v_item uuid := gen_random_uuid();
  v_retired uuid := gen_random_uuid();
  v_sku uuid;
  v_n integer;
  v_text text;
  v_key text;
  v_t text;
begin
  -- Access: staff read, nobody writes the tables directly.
  foreach v_t in array array['workflow_list', 'workflow_step', 'workflow_item', 'workflow_card', 'workflow_move'] loop
    if not (select relrowsecurity from pg_class where oid = ('pim.' || v_t)::regclass)
       or not has_table_privilege('authenticated', 'pim.' || v_t, 'select')
       or has_table_privilege('authenticated', 'pim.' || v_t, 'insert, update, delete')
       or has_table_privilege('anon', 'pim.' || v_t, 'select') then
      raise exception 'wrong access on pim.%', v_t;
    end if;
  end loop;
  if has_function_privilege('anon', 'api.pm_set_list_stage(uuid, uuid, text)', 'execute')
     or has_function_privilege('authenticated', 'pim.workflow_require_writer()', 'execute') then
    raise exception 'wrong access on the functions';
  end if;

  -- Steps: 23 shared steps plus the second track's five per project list.
  select id into v_flow from pim.workflow_list where name = 'Customer Refresh';
  select id into v_lm from pim.workflow_list where name = 'Licensing Management';
  select id into v_ss from pim.workflow_list where name = 'Sourcing/Sampling Projects';
  select count(*) into v_n from pim.workflow_step where flow_list_id = v_flow;
  if v_n <> 28 then raise exception 'Customer Refresh has % steps, expected 28', v_n; end if;
  if exists (
    select 1 from pim.workflow_step group by column_key
    having count(distinct name) > 1 and column_key not in ('project:100')
  ) then
    raise exception 'one board column has two different names';
  end if;

  -- Two staff members with a writing role.
  -- Replica mode skips the sign-up triggers, which need an invitation.
  set local session_replication_role = replica;
  insert into auth.users (id, email) values
    (v_a_auth, 'pim-lists-a@fixture.invalid'), (v_b_auth, 'pim-lists-b@fixture.invalid');
  set local session_replication_role = origin;
  insert into app.profile (auth_user_id, email, status) values
    (v_a_auth, 'pim-lists-a@fixture.invalid', 'active'), (v_b_auth, 'pim-lists-b@fixture.invalid', 'active');
  select id into v_a from app.profile where auth_user_id = v_a_auth;
  select id into v_b from app.profile where auth_user_id = v_b_auth;
  delete from app.user_role where profile_id in (v_a, v_b);
  delete from app.app_access where profile_id in (v_a, v_b);
  insert into app.app_access (profile_id, app) values (v_a, 'pm'), (v_b, 'pm');
  insert into app.user_role (profile_id, role_id)
  select p.id, r.id from app.role r cross join (values (v_a), (v_b)) p (id) where r.slug = 'licensing';

  insert into plm.item (id, item_number, description, status, source_system, source_id) values
    (v_item, 'CONTRACT7214A', 'contract test item', 'active', 'coldlion', 'contract-7214-a'),
    (v_retired, 'CONTRACT7214B', 'contract test item', 'inactive', 'coldlion', 'contract-7214-b');
  insert into pim.product (id, external_source, external_id, name) values
    (v_project, 'contract-7214', 'p1', 'contract project one'),
    (v_other_project, 'contract-7214', 'p2', 'contract project two');
  insert into pim.workflow_item (product_id, flow_list_id) values (v_project, v_flow), (v_other_project, v_flow);
  insert into pim.workflow_card (product_id, list_id, step_id)
  select p.id, v_flow, s.id from pim.workflow_step s cross join (values (v_project), (v_other_project)) p (id)
  where s.flow_list_id = v_flow and s.column_key = 'project:500';

  perform set_config('request.jwt.claim.sub', v_a_auth::text, true);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_a_auth, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);

  -- Adding SKUs.
  perform pg_temp.expect_refusal(format('select api.pm_add_project_skus(%L, array[%L]::uuid[])', v_project, v_item),
    'PM_PROJECT_NOT_AT_BUYER_PICKS');
  perform api.pm_set_list_stage(v_project, v_flow, 'project:600');
  perform api.pm_set_list_stage(v_other_project, v_flow, 'project:600');
  perform pg_temp.expect_refusal(format('select api.pm_add_project_skus(%L, array[%L]::uuid[])', v_project, v_retired),
    'PM_ITEM_NOT_CURRENT');
  select product_id into v_sku from api.pm_add_project_skus(v_project, array[v_item]);
  if v_sku is null then raise exception 'the SKU was not added'; end if;
  select count(*) into v_n from api.pm_add_project_skus(v_project, array[v_item]);
  if v_n <> 0 then raise exception 'the same SKU was added twice'; end if;
  perform pg_temp.expect_refusal(format('select api.pm_add_project_skus(%L, array[%L]::uuid[])', v_other_project, v_item),
    'PM_SKU_ON_ANOTHER_PROJECT');
  perform pg_temp.expect_refusal(format('select api.pm_set_list_stage(%L, %L, %L)', v_project, v_flow, 'project:500'),
    'PM_PROJECT_FOLLOWS_SKUS');

  -- Forward: skippable steps may be passed over, others may not.
  perform pg_temp.expect_refusal(format('select api.pm_set_list_stage(%L, %L, %L)', v_sku, v_lm, 'concept:1100'),
    'PM_STEP_SKIPPED');
  perform api.pm_set_list_stage(v_sku, v_lm, 'sku:1000');
  perform pg_temp.expect_refusal(format('select api.pm_set_list_stage(%L, %L, %L)', v_sku, v_ss, 'sampling:1200'),
    'PM_CARD_NOT_ON_LIST');
  perform api.pm_set_list_stage(v_sku, v_lm, 'concept:1100');

  -- The project card shows its slowest active SKU.
  select column_key into v_key from api.pm_list_board_page(v_flow, 'contract project one');
  if v_key is distinct from 'concept:1100' then raise exception 'project card shows %, expected its SKU''s step', v_key; end if;

  -- Concept: Concept Approved w Comments and Concept Approved are alternatives.
  perform api.pm_set_list_stage(v_sku, v_lm, 'concept:1200');
  perform pg_temp.expect_refusal(format('select api.pm_set_list_stage(%L, %L, %L)', v_sku, v_lm, 'joined:1600'),
    'PM_STEP_SKIPPED');
  perform api.pm_set_list_stage(v_sku, v_lm, 'concept:1400');
  perform pg_temp.expect_refusal(format('select api.pm_set_list_stage(%L, %L, %L)', v_sku, v_lm, 'joined:1600'),
    'PM_JOIN_NOT_READY');

  -- Sampling runs at the same time and has no skippable step.
  perform pg_temp.expect_refusal(format('select api.pm_set_list_stage(%L, %L, %L)', v_sku, v_ss, 'sampling:1300'),
    'PM_STEP_SKIPPED');
  foreach v_key in array array['sampling:1200', 'sampling:1300', 'sampling:1400', 'sampling:1500'] loop
    perform api.pm_set_list_stage(v_sku, v_ss, v_key);
  end loop;

  -- Joined: both boards move together, from either one.
  perform api.pm_set_list_stage(v_sku, v_lm, 'joined:1600');
  perform api.pm_set_list_stage(v_sku, v_ss, 'joined:1800');
  select count(*) into v_n from pim.workflow_card c join pim.workflow_step s on s.id = c.step_id
  where c.product_id = v_sku and s.column_key = 'joined:1800';
  if v_n <> 2 then raise exception 'the two boards are not on the same joined step'; end if;
  perform api.pm_set_list_stage(v_sku, v_lm, 'joined:2300');

  -- Back: one step only, except straight to Ready to Submit.
  perform pg_temp.expect_refusal(format('select api.pm_set_list_stage(%L, %L, %L)', v_sku, v_lm, 'joined:1600'),
    'PM_BACK_ONE_STEP_ONLY');
  perform api.pm_set_list_stage(v_sku, v_lm, 'concept:1100');
  select s.column_key into v_key from pim.workflow_card c join pim.workflow_step s on s.id = c.step_id
  where c.product_id = v_sku and c.list_id = v_ss;
  if v_key <> 'sampling:1500' then raise exception 'sampling went to %, expected PPS Received', v_key; end if;

  -- A mistake: only the person who made the last change may put it back.
  perform set_config('request.jwt.claim.sub', v_b_auth::text, true);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_b_auth, 'role', 'authenticated')::text, true);
  perform pg_temp.expect_refusal(format('select api.pm_set_list_stage(%L, %L, %L)', v_sku, v_lm, 'joined:2300'),
    'PM_STEP_SKIPPED');
  perform set_config('request.jwt.claim.sub', v_a_auth::text, true);
  perform set_config('request.jwt.claims', jsonb_build_object('sub', v_a_auth, 'role', 'authenticated')::text, true);
  perform api.pm_set_list_stage(v_sku, v_lm, 'joined:2300');
  select count(*) into v_n from pim.workflow_move where product_id = v_sku and is_correction;
  if v_n <> 1 then raise exception '% corrections recorded, expected 1', v_n; end if;
  select stage into v_text from pim.product where id = v_sku;
  if v_text <> 'Production Approved' then raise exception 'product stage is %', v_text; end if;

  -- Leaving the joined steps from sampling returns the concept to its original approval.
  perform api.pm_set_list_stage(v_sku, v_ss, 'sampling:1100');
  select s.name into v_text from pim.workflow_card c join pim.workflow_step s on s.id = c.step_id
  where c.product_id = v_sku and c.list_id = v_lm;
  if v_text <> 'Concept Approved w Comments' then raise exception 'concept went to %', v_text; end if;

  -- Dropped: leaves the boards, cannot move, and the item can join another project.
  perform api.pm_set_sku_state(v_sku, 'dropped', 'contract test');
  perform pg_temp.expect_refusal(format('select api.pm_set_list_stage(%L, %L, %L)', v_sku, v_lm, 'concept:1100'),
    'PM_SKU_NOT_ACTIVE');
  select count(*) into v_n from api.pm_list_board_page(v_lm, 'CONTRACT7214A');
  if v_n <> 0 then raise exception 'a dropped SKU is still on the board'; end if;
  perform api.pm_add_project_skus(v_other_project, array[v_item]);
  perform pg_temp.expect_refusal(format('select api.pm_set_sku_state(%L, %L)', v_sku, 'active'),
    'PM_SKU_ON_ANOTHER_PROJECT');
  perform pg_temp.expect_refusal(format('select api.pm_set_sku_state(%L, %L)', v_project, 'dropped'), 'PM_NOT_A_SKU');

  -- A writing role without PopPIM access is not enough.
  perform set_config('role', v_runner, true);
  delete from app.app_access where profile_id = v_a;
  perform set_config('role', 'authenticated', true);
  perform pg_temp.expect_refusal(format('select api.pm_set_list_stage(%L, %L, %L)', v_project, v_flow, 'project:500'),
    'PM_WRITE_NOT_ALLOWED');
  perform set_config('role', v_runner, true);
  insert into app.app_access (profile_id, app) values (v_a, 'pm');

  -- Someone who can only look sees the board but cannot change it.
  perform set_config('role', v_runner, true);
  delete from app.user_role where profile_id = v_a;
  perform set_config('role', 'authenticated', true);
  select count(*) into v_n from api.pm_list_board_page(v_flow, 'contract project');
  if v_n <> 2 then raise exception 'a viewer saw % cards, expected 2', v_n; end if;
  perform pg_temp.expect_refusal(format('select api.pm_set_list_stage(%L, %L, %L)', v_project, v_flow, 'project:500'),
    'PM_WRITE_NOT_ALLOWED');
  perform pg_temp.expect_refusal(format('select api.pm_add_project_skus(%L, array[%L]::uuid[])', v_project, v_item),
    'PM_WRITE_NOT_ALLOWED');
  perform pg_temp.expect_refusal(format('select api.pm_set_sku_state(%L, %L)', v_sku, 'active'), 'PM_WRITE_NOT_ALLOWED');
  perform set_config('role', v_runner, true);
  delete from app.app_access where profile_id = v_a;
  perform set_config('role', 'authenticated', true);
  select count(*) into v_n from pim.workflow_card;
  if v_n <> 0 then raise exception 'someone without PopPIM access saw % cards', v_n; end if;
  perform set_config('role', v_runner, true);
end;
$$;

rollback;
