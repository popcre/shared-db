-- #8104: use the same primary number as the DesignFlow status lookup.
-- Keep historical source references in the audit data.
-- derived-from: 20260722163000, 20260727154500, 20261226163500
do $link$
declare
  reader regprocedure;
  original text;
  revised text;
begin
  foreach reader in array array[
    'api.db_data_admin_customer_list(text,text,text,text,boolean,text,text,text,integer,uuid)'::regprocedure,
    'app.db_data_admin_customer_row(uuid)'::regprocedure
  ] loop
    original := pg_get_functiondef(reader);
    revised := regexp_replace(original,
      $old$from core\.company_source_ref plr\s+where plr\.company_id = c\.id\s+and plr\.source_system = 'designflow_plm'$old$,
      'from dflow_prod.customer_number n where n.customer_id = c.id and n.is_primary');
    if revised = original then
      raise exception 'Expected DesignFlow linkage check missing in %', reader;
    end if;
    execute revised;
  end loop;
end;
$link$;
