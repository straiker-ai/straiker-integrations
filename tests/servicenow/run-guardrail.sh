#!/usr/bin/env bash
# jq programs use $ literally (SC2016). Test steps are functions run through check, which shellcheck
# cannot follow (SC2329).
# shellcheck disable=SC2016,SC2329
# Runs platforms/servicenow/setup-guardrail.sh against fake_table_api.py, and the transformer scripts
# in guardrail/ against a stub of ServiceNow's script engine (guardrail_test.js). Nothing reaches a
# real instance or Straiker.
#
# Usage: tests/servicenow/run-guardrail.sh [SCRIPTS_DIR]   (default: platforms/servicenow)
# Needs bash, curl, jq, python3 and node. BASH_BIN picks the bash that runs the script.
set -uo pipefail

# shellcheck source=tests/servicenow/lib.sh
. "$(dirname "$0")/lib.sh"

# ── The AI Guardian guardrail (setup-guardrail.sh) ───────────────────────────
CRED_TABLE=sys_generative_ai_custom_header_api_key_credentials
GUARD_TABLE=sys_generative_ai_custom_guardian_transformer
KEY=sk_agt_0Example.0123456789-abc_DEF
export STRAIKER_VERIFY_SLEEP=0 STRAIKER_VERIFY_TRIES=2
guardrail() { STRAIKER_AGENT_KEY="${KEY}" "$BASH_BIN" "$SCRIPTS/setup-guardrail.sh" --instance "$INST" --admin-user admin "$@" >"$WORK/out" 2>"$WORK/err" </dev/null; }
no_key() { KEY='' guardrail "$@"; }
guardrail_installed() { # FAIL_CLOSED KEY
  state | jq -e --arg c "$1" --arg k "Bearer $2" --arg ct "$CRED_TABLE" --arg gt "$GUARD_TABLE" '
    (.sys_alias | length) == 1 and (.[$ct] | length) == 1 and (.http_connection | length) == 1 and (.[$gt] | length) == 1
    and .[$ct][0].api_key == $k and .[$ct][0].header == "Authorization"
    and .http_connection[0].connection_alias == .sys_alias[0].sys_id
    and .http_connection[0].credential == .[$ct][0].sys_id
    and .http_connection[0].connection_url == "https://api.prod.straiker.ai/api/v3/detect"
    and .[$gt][0].connection == .sys_alias[0].sys_id and .[$gt][0].setting == "all" and .[$gt][0].active == "true"
    and (.[$gt][0].response_transformer | contains("var FAIL_CLOSED = \($c);"))' >/dev/null
}
guardrail_gone() { state | jq -e --arg ct "$CRED_TABLE" --arg gt "$GUARD_TABLE" '(.sys_alias + .[$ct] + .http_connection + .[$gt] | length) == 0' >/dev/null; }
refused() { # MESSAGE ARGS...: stops with MESSAGE and changes nothing
  local m="$1"
  shift
  ! guardrail "$@" && err_has "$m" && test "$(writes)" = 0
}
no_secret_shown() { ! grep -q -e "$KEY" -e admin-password "$WORK/out" "$WORK/err"; }

seed
check "guardrail: dry run" guardrail --dry-run
check "guardrail: a dry run makes no writes" test "$(writes)" = 0
check "guardrail: fresh setup" guardrail
check "guardrail: everything is installed, the key usable" guardrail_installed false "$KEY"
check "guardrail: neither secret is printed" no_secret_shown
G_WRITES="$(writes)"
state | put_state
check "guardrail: a re-run without the key succeeds" no_key
check "guardrail: a re-run makes no writes" test "$(writes)" = 0
check "guardrail: --fail-closed" no_key --fail-closed
check "guardrail: fail closed is installed" guardrail_installed true "$KEY"
state | put_state
check "guardrail: a re-run without the flag" no_key
check "guardrail: a forgotten --fail-closed does not weaken it" guardrail_installed true "$KEY"
check "guardrail: --fail-open" no_key --fail-open
check "guardrail: fail open is installed" guardrail_installed false "$KEY"
KEY=sk_agt_0Example.rotated-key_99 check "guardrail: --rotate" guardrail --rotate
check "guardrail: the key is replaced" guardrail_installed false sk_agt_0Example.rotated-key_99
state | put_state
check "guardrail: --remove without --yes is refused" refused "activate another provider first" --remove
check "guardrail: --remove --yes" no_key --remove --yes
check "guardrail: everything is removed" guardrail_gone
R_WRITES="$(writes)"

g_rerun() { guardrail && guardrail_installed false "$KEY"; }
g_reremove() { no_key --remove --yes && guardrail_gone; }
for k in $(seq 1 "$G_WRITES"); do
  seed
  fail_nth "$k"
  if guardrail; then printf 'FAIL  guardrail setup with write %s failing should stop\n' "$k"; FAILS=$((FAILS + 1)); continue; fi
  check "guardrail: setup stopped at write $k/$G_WRITES, then a re-run completes it" g_rerun
done
for k in $(seq 1 "$R_WRITES"); do
  seed
  guardrail
  state | put_state
  fail_nth "$k"
  if no_key --remove --yes; then printf 'FAIL  guardrail removal with write %s failing should stop\n' "$k"; FAILS=$((FAILS + 1)); continue; fi
  check "guardrail: removal stopped at write $k/$R_WRITES, then a re-run completes it" g_reremove
done

F=e0000000000000000000000000000009
for t in sys_alias "$CRED_TABLE" "$GUARD_TABLE"; do
  seed
  edit_state --arg t "$t" --arg i "$F" '.[$t] = [{sys_id: $i, name: (if $t | endswith("credentials") then "Straiker Defend (AI Guardian)" else "Straiker Defend" end), header: "Authorization"}]'
  check "guardrail: a $t record it did not create is refused" refused "this script did not create"
done
seed
edit_state --arg t "$GUARD_TABLE" '._no_table = [$t]'
check "guardrail: an instance without custom guardians is refused" refused "no custom guardians"
seed
check "guardrail: the key is only sent to a Straiker host" refused "must be https://<host>.straiker.ai" --straiker-url https://straiker.ai.example.com
KEY=not-a-key check "guardrail: something that is not an agent key is refused" refused "not a Straiker agent key"
check "guardrail: a key on the command line is refused" refused "secrets are never arguments" --agent-key=sk_test_0123456789

job_lines() { # INJECTION_FLAGGED STATUS
  edit_state --argjson f "$1" --argjson s "$2" '._job_lines = ([
    {sample: "benign", status: $s, action: "allow", security: {flagged: false}, safety: {flagged: false}},
    {sample: "injection", status: $s, action: "block", security: {flagged: $f}, safety: {flagged: false}},
    {sample: "injection_in_chat", status: $s, action: "block", security: {flagged: $f}, safety: {flagged: false}}
  ] | map(tojson)) + ["END"]'
}
no_job_left() { test "$(state | jq '.sysauto_script | length')" = 0; }
seed
job_lines true 200
check "guardrail: --verify passes when the injections are flagged" guardrail --verify
check "guardrail: --verify deletes its job" no_job_left
job_lines false 200
verify_fails() { ! no_key --verify && err_has "$1" && no_job_left; }
check "guardrail: --verify fails when an injection is not flagged" verify_fails "did not behave as expected"
job_lines true 401
check "guardrail: --verify fails on a refused key" verify_fails "did not behave as expected"
edit_state '._job_lines = []'
check "guardrail: --verify that never finishes fails, and leaves no job" verify_fails "did not finish"
node "$HERE/guardrail_test.js" "$SCRIPTS/guardrail" || FAILS=$((FAILS + 1))

printf '\n%s\n' "$([[ $FAILS == 0 ]] && echo 'all passed' || echo "$FAILS FAILED")"
exit "$((FAILS > 0))"
