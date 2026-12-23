#!/usr/bin/env bash
# Runs the migration + RLS tests on a THROWAWAY local Postgres (never Supabase).
# Usage: supabase/tests/sql/run.sh   (needs Homebrew postgresql@16+ on PATH)
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
MIG="$HERE/../../migrations"
TMP="${TMPDIR:-/tmp}/curion-sqltest-$$"
PORT="${PGTEST_PORT:-54329}"
mkdir -p "$TMP"
LC_ALL=C initdb -D "$TMP/data" -U postgres -A trust --locale=C -E UTF8 >/dev/null
LC_ALL=en_US.UTF-8 LANG=en_US.UTF-8 pg_ctl -D "$TMP/data" -o "-p $PORT -k $TMP -c listen_addresses=''" -l "$TMP/log" -w start >/dev/null
trap 'pg_ctl -D "$TMP/data" stop -m fast >/dev/null 2>&1; rm -rf "$TMP"' EXIT
sleep 1
PSQL=(psql -h "$TMP" -p "$PORT" -U postgres -d postgres -v ON_ERROR_STOP=1 -q)
"${PSQL[@]}" -f "$HERE/00_replica_schema.sql"
"${PSQL[@]}" -f "$HERE/01_seed.sql"
echo "== RLS baseline (live policies, before migrations)"
"${PSQL[@]}" -t -f "$HERE/rls_test.sql"
"${PSQL[@]}" -t -A -c "select tablename||'|'||policyname||'|'||cmd||'|'||roles::text||'|'||permissive from pg_policies where schemaname='public' order by 1" > "$TMP/policies_before"
for f in "$MIG"/20261217*.sql; do
  echo "== apply $(basename "$f")"
  "${PSQL[@]}" -1 -f "$f"
done
echo "== re-apply all (idempotency check)"
for f in "$MIG"/20261217*.sql; do "${PSQL[@]}" -1 -f "$f" >/dev/null; done
"${PSQL[@]}" -t -A -c "select tablename||'|'||policyname||'|'||cmd||'|'||roles::text||'|'||permissive from pg_policies where schemaname='public' order by 1" > "$TMP/policies_after"
# Policies of tables that existed before must be unchanged (new tables add their own).
cut -d'|' -f1 "$TMP/policies_before" | sort -u > "$TMP/tables_before"
awk -F'|' 'NR==FNR{t[$1];next} ($1 in t)' "$TMP/tables_before" "$TMP/policies_after" > "$TMP/policies_after_existing"
diff "$TMP/policies_before" "$TMP/policies_after_existing" && echo "policy names/commands/roles unchanged on existing tables"
"${PSQL[@]}" -t -A -c "select count(*) from pg_policies where schemaname='public' and (qual ~ 'auth\.uid\(\)' and qual !~ 'SELECT auth\.uid\(\)')" | grep -qx 0 && echo "no per-row auth.uid() left in policies"
echo "== RLS after migrations"
"${PSQL[@]}" -t -f "$HERE/rls_test.sql"
echo "== migration tests"
"${PSQL[@]}" -f "$HERE/migrations_test.sql" 2>&1 | grep -E "pass:|FAIL|ERROR|PASSED" 
echo "== profile sync + start idempotency (migration 7)"
"${PSQL[@]}" -f "$HERE/sync_start_test.sql" 2>&1 | grep -E "pass:|FAIL|ERROR|DONE"
echo "== profile history + recovery (migration 8)"
"${PSQL[@]}" -f "$HERE/history_recovery_test.sql" 2>&1 | grep -E "pass:|FAIL|ERROR|DONE"
echo "== concurrency (parallel sessions)"
"$HERE/concurrency_test.sh" "${PSQL[@]}"
echo "== credit analytics (applied twice)"
for i in 1 2; do "${PSQL[@]}" -1 -f "$MIG/20261224000100_credit_analytics.sql" >/dev/null; done
"${PSQL[@]}" -f "$HERE/credit_analytics_test.sql" 2>&1 | grep -E "pass:|FAIL|ERROR|PASSED"
if [ -n "${SCALE:-}" ]; then echo "== credit analytics at 12,000 subscribers"; "${PSQL[@]}" -t -f "$HERE/credit_analytics_scale.sql" 2>&1 | grep -E "SCALE|Time|ERROR"; fi
