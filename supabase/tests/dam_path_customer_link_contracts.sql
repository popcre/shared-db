-- u2giants/popdam3#2299: the folder triggers on public.assets and
-- public.style_groups link customer_id, not only the customer text.
--
-- Runs against a THROWAWAY local Supabase stack
-- (.github/workflows/database-contract-tests.yml). Every value is invented.

begin;

do $$
declare
  b constant text := 'Decor/Character Licensed/____New Structure/In Development/Customer Adopted/';
  v_one uuid;
  v_two uuid;
  v_three uuid;
  v_sg uuid;
  v_as uuid;
  r record;
begin
  insert into core.customer (name, display_name) values ('Zzlinkone Inc', 'Zzlinkone') returning id into v_one;
  insert into core.customer (name, display_name) values ('Zzlinktwo', 'Zzlinktwo Stores') returning id into v_two;

  -- 1. A new group is linked and takes the shared name.
  insert into public.style_groups (sku, folder_path)
  values ('ZZLINK-SKU-1', b || 'Zzlinktwo/Zz Wall 2026/ZZLINK-SKU-1') returning id into v_sg;
  select * into r from public.style_groups where id = v_sg;
  if r.customer_id is distinct from v_two or r.customer is distinct from 'Zzlinktwo Stores'
     or r.program is distinct from 'Zz Wall 2026' then
    raise exception 'CL-1: new group: % % %', r.customer_id, r.customer, r.program;
  end if;

  -- 2. Moving the group relinks it.
  update public.style_groups set folder_path = b || 'Zzlinkone/Zz Wall 2026/ZZLINK-SKU-1' where id = v_sg;
  select * into r from public.style_groups where id = v_sg;
  if r.customer_id is distinct from v_one or r.customer is distinct from 'Zzlinkone' then
    raise exception 'CL-2: moved group: % %', r.customer_id, r.customer;
  end if;

  -- 3. An unknown customer keeps its folder text and no link.
  update public.style_groups set folder_path = b || 'Zzunknownshop/Zz Wall 2026/ZZLINK-SKU-1' where id = v_sg;
  select * into r from public.style_groups where id = v_sg;
  if r.customer_id is not null or r.customer is distinct from 'Zzunknownshop' then
    raise exception 'CL-3: unknown customer: % %', r.customer_id, r.customer;
  end if;

  -- 4. Leaving the customer folders clears the link.
  update public.style_groups set folder_path = b || 'Zzlinkone/Zz Wall 2026/ZZLINK-SKU-1' where id = v_sg;
  update public.style_groups set folder_path = '/zzlink/1' where id = v_sg;
  select * into r from public.style_groups where id = v_sg;
  if r.customer_id is not null or r.customer is not null then
    raise exception 'CL-4: group outside customer folders: % %', r.customer_id, r.customer;
  end if;

  -- 4b. #8334: after the shared customer is renamed, a folder rewrite inside the
  -- same customer folder keeps the link and shows the new name.
  insert into core.customer (name, display_name) values ('Zzlinkthree', 'Zzlinkthree') returning id into v_three;
  update public.style_groups set folder_path = b || 'Zzlinkthree/Zz Wall 2026/ZZLINK-SKU-1' where id = v_sg;
  update core.customer set name = 'Zzrenamed', display_name = 'Zzrenamed' where id = v_three;
  update public.style_groups set folder_path = b || 'Zzlinkthree/Zz Wall 2027/ZZLINK-SKU-1' where id = v_sg;
  select * into r from public.style_groups where id = v_sg;
  if r.customer_id is distinct from v_three or r.customer is distinct from 'Zzrenamed' then
    raise exception 'CL-4b: a rewrite after a customer rename lost the link: % %', r.customer_id, r.customer;
  end if;

  -- 5. Files: linked when added, relinked when moved, cleared when moved out.
  insert into public.assets (filename, relative_path, file_type, quick_hash, modified_at)
  values ('zzlink.psd', b || 'Zzlinkone/Zz Wall 2026/ZZLINK/zzlink.psd', 'psd', 'zzlink', now()) returning id into v_as;
  if (select customer_id from public.assets where id = v_as) is distinct from v_one then
    raise exception 'CL-5a: a new file was not linked';
  end if;
  update public.assets set relative_path = b || 'Zzlinktwo/Zz Wall 2026/ZZLINK/zzlink.psd' where id = v_as;
  if (select customer_id from public.assets where id = v_as) is distinct from v_two then
    raise exception 'CL-5b: a moved file was not relinked';
  end if;

  -- 6. A rename inside the same customer keeps the file's link.
  update public.assets set customer_id = v_one where id = v_as;
  update public.assets set relative_path = b || 'Zzlinktwo/Zz Wall 2027/ZZLINK/zzlink.psd' where id = v_as;
  if (select customer_id from public.assets where id = v_as) is distinct from v_one then
    raise exception 'CL-6: a rename inside one customer changed the link';
  end if;
  update public.assets set relative_path = 'zzlink/zzlink.psd' where id = v_as;
  if (select customer_id from public.assets where id = v_as) is not null then
    raise exception 'CL-5c: a file outside customer folders kept its link';
  end if;
end $$;

rollback;
