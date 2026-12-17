#!/usr/bin/env bash
# Real concurrency: N parallel sessions. Usage: concurrency_test.sh <psql args...>
set -euo pipefail
PSQL=("$@")
N=8
D='00000000-0000-0000-0000-00000000000d'
F2='44444444-4444-4444-4444-444444444444'
"${PSQL[@]}" -c "insert into auth.users(id) values ('$D') on conflict do nothing;
  insert into public.simulator_cases(id, slug, title, is_published, is_free, intro) values ('$F2','free2','Free 2',true,true,'{}') on conflict do nothing;
  insert into public.profiles(user_id, state) values ('$D', '{\"lifetimeXP\":0}') on conflict do nothing;"
AS_D="select set_config('request.jwt.claim.sub','$D',true); set local role authenticated;"
OUT=$(mktemp -d)
# 1) N simultaneous starts of the free case (old-app style: no request id).
for i in $(seq $N); do
  ( "${PSQL[@]}" -t -A -c "begin; $AS_D select pg_sleep(0.2); select public.sim_start_encounter('$F2')->>'encounter_id'; commit;" > "$OUT/s$i" 2>&1 || echo "ERR" >> "$OUT/s$i" ) &
done
wait
ids=$(cat "$OUT"/s* | grep -E '^[0-9a-f-]{36}$' | grep -vx "$D" | sort -u | wc -l | tr -d ' ')
errs=$( (grep -l ERR "$OUT"/s* 2>/dev/null || true) | wc -l | tr -d ' ')
rows=$("${PSQL[@]}" -t -A -c "select count(*) from public.simulator_encounters where user_id='$D' and case_id='$F2'")
[ "$ids" = 1 ] && [ "$errs" = 0 ] && [ "$rows" = 1 ] && echo "pass: $N simultaneous free-case starts → 1 encounter, all got the same id, no errors" \
  || { echo "FAIL: starts ids=$ids errs=$errs rows=$rows"; cat "$OUT"/s*; exit 1; }
# 2) N devices saving with the same expected version at once → exactly one wins.
V=$("${PSQL[@]}" -t -A -c "select version from public.profiles where user_id='$D'")
for i in $(seq $N); do
  ( "${PSQL[@]}" -t -A -c "begin; $AS_D select pg_sleep(0.2); select public.save_profile('{\"lifetimeXP\":$((i*10))}', $V)->>'ok'; commit;" > "$OUT/p$i" 2>&1 ) &
done
wait
oks=$(cat "$OUT"/p* | grep -cx true || true); confl=$(cat "$OUT"/p* | grep -cx false || true)
nv=$("${PSQL[@]}" -t -A -c "select version from public.profiles where user_id='$D'")
[ "$oks" = 1 ] && [ "$confl" = $((N-1)) ] && [ "$nv" = $((V+1)) ] && echo "pass: $N simultaneous saves at v$V → 1 saved, $((N-1)) conflicts, version v$nv" \
  || { echo "FAIL: saves ok=$oks conflicts=$confl version=$nv"; cat "$OUT"/p*; exit 1; }
rm -rf "$OUT"
echo CONCURRENCY_DONE
