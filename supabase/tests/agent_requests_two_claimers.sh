#!/usr/bin/env bash
set -euo pipefail

# u2giants/popdam3#2107: two claimers never get the same request.
# Two real sessions, so the first one still holds its row lock when the second
# asks. Runs only in CI's throwaway local Supabase database.
log="$(mktemp)"
sql() { psql -v ON_ERROR_STOP=1 --no-psqlrc -Atq "$@"; }
a=00000000-0000-4000-8000-0000002107a1
b=00000000-0000-4000-8000-0000002107b1

cleanup() {
  sql -c "delete from public.agent_requests where requested_by = '$a';
          delete from public.agent_registrations where id in ('$a', '$b')" >/dev/null 2>&1 || true
  rm -f "$log"
}
trap cleanup EXIT
sql -c "insert into public.agent_registrations (id, agent_name, agent_type, agent_key_hash)
        values ('$a', 'zztest-race-a', 'bridge', 'zztest-race-a'), ('$b', 'zztest-race-b', 'bridge', 'zztest-race-b')"

enqueue() { sql -c "select request_id from public.enqueue_agent_request('PATH_TEST', '{}', null, null, '$a')"; }
claim() { sql -c "select request_id from public.claim_agent_requests('$1', array['PATH_TEST'])"; }

first="$(enqueue)"
PGAPPNAME=agent-requests-first sql >"$log" 2>&1 <<SQL &
begin;
select request_id from public.claim_agent_requests('$a', array['PATH_TEST']);
select pg_sleep(4);
commit;
SQL
holder=$!
ready=false
for _ in $(seq 1 100); do
  if [ "$(sql -c "select count(*) from pg_stat_activity where application_name = 'agent-requests-first' and query like 'select pg_sleep(%'")" = 1 ]; then
    ready=true
    break
  fi
  sleep 0.1
done
[ "$ready" = true ] || { echo "the first claimer did not reach its open transaction" >&2; cat "$log" >&2; exit 1; }

# One request, held but not committed: the second agent gets nothing, without waiting.
export PGOPTIONS='-c statement_timeout=2s'
got="$(claim "$b")"
[ -z "$got" ] || { echo "two claimers got the same request: $got" >&2; exit 1; }
# A second request goes to the second agent, past the locked one.
second="$(enqueue)"
got="$(claim "$b")"
[ "$got" = "$second" ] || { echo "the second claimer got '$got' instead of the waiting request" >&2; exit 1; }
# Both claims were made while the first one was still open.
[ "$(sql -c "select status from public.agent_requests where id = '$first'")" = waiting ] \
  || { echo "the first claim ended too early, so nothing was proved" >&2; exit 1; }

wait "$holder"
grep -qx "$first" "$log" || { echo "the first claimer did not get the first request" >&2; cat "$log" >&2; exit 1; }
got="$(claim "$b")"
[ -z "$got" ] || { echo "a held request was handed out again: $got" >&2; exit 1; }
echo "agent requests, two claimers: PASS"
