-- CI only. Pass 2 still needs these tables and their policies for
-- 20261021190604_public_admin_rls_initplans.sql. Apply the three public
-- drops from 20261225091103 after that replay. The two DAM drops stay in
-- the migration, since the baseline does not recreate those tables.
drop table if exists public.prod_order_headers_raw;
drop table if exists public.prod_order_headers_current;
drop table if exists public.prod_order_sync_runs;
