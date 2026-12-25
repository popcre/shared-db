#!/usr/bin/env bash
set -euo pipefail

# u2giants/popcrm-web#104, "locks against a concurrent link": a record linked to a
# department while it is being deleted must never lose that link silently.
# Two real sessions. Runs only in CI's throwaway local Supabase database.
export PGOPTIONS='-c statement_timeout=20s'
sql() { psql -v ON_ERROR_STOP=1 --no-psqlrc -Atq "$@"; }
log="$(mktemp)"
dept=00000000-0000-4000-8000-000000104001
co=00000000-0000-4000-8000-000000104002
note=00000000-0000-4000-8000-000000104003
as_admin="set request.jwt.claims = '{\"role\":\"authenticated\",\"app_metadata\":{\"roles\":[\"administrator\"]}}';"

cleanup() {
  sql -c "delete from crm.note where id = '$note'; delete from crm.department where id = '$dept';
          delete from core.customer where id = '$co'" >/dev/null 2>&1 || true
  rm -f "$log"
}
trap cleanup EXIT

wait_for() { # wait_for <application name>: its transaction is open and sleeping
  for _ in $(seq 1 100); do
    [ "$(sql -c "select count(*) from pg_stat_activity where application_name = '$1' and query like 'select pg_sleep(%'")" = 1 ] && return
    sleep 0.1
  done
  echo "$1 did not reach its open transaction" >&2; cat "$log" >&2; exit 1
}

sql -c "insert into core.customer (id, name, company_type, status) values ('$co', 'zztest-race-104', 'customer', 'active');
        insert into crm.department (id, company_id, name) values ('$dept', '$co', 'zztest-race-104')"
[ "$(sql -c "$as_admin" -c "select app.has_role('administrator')")" = t ] \
  || { echo "the fixture caller is not an administrator" >&2; exit 1; }

# 1. The link comes first, not yet committed: the delete waits, counts it and refuses.
PGAPPNAME=crm-race-link sql >"$log" 2>&1 <<SQL &
begin;
insert into crm.note (id, body, department_id) values ('$note', 'zztest-race-104', '$dept');
select pg_sleep(3);
commit;
SQL
holder=$!
wait_for crm-race-link
if out="$(sql -v VERBOSITY=verbose -c "$as_admin" -c "select api.crm_delete_department('$dept')" 2>&1)"; then
  echo "the delete ignored a record being linked" >&2; exit 1
fi
wait "$holder"
[[ "$out" == *23503* && "$out" == *'"notes": 1'* ]] || { echo "unexpected refusal: $out" >&2; exit 1; }
[ "$(sql -c "select department_id from crm.note where id = '$note'")" = "$dept" ] \
  || { echo "the new link was lost" >&2; exit 1; }

# 2. The delete comes first, not yet committed: the new link waits, then is refused.
sql -c "delete from crm.note where id = '$note'"
PGAPPNAME=crm-race-delete sql >"$log" 2>&1 <<SQL &
$as_admin
begin;
select api.crm_delete_department('$dept');
select pg_sleep(3);
commit;
SQL
holder=$!
wait_for crm-race-delete
if out="$(sql -v VERBOSITY=verbose -c "insert into crm.note (id, body, department_id) values ('$note', 'zztest-race-104', '$dept')" 2>&1)"; then
  echo "a record was linked to a deleted department" >&2; exit 1
fi
wait "$holder"
[[ "$out" == *23503* ]] || { echo "unexpected link error: $out" >&2; exit 1; }
[ "$(sql -c "select count(*) from crm.department where id = '$dept'")" = 0 ] || { echo "the delete did not finish" >&2; exit 1; }
echo "crm delete department race: PASS"
