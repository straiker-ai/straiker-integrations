#!/usr/bin/env bash
# jq programs and the rendered rule use $ literally (SC2016). Test steps are functions run through
# check, which shellcheck cannot follow (SC2329).
# shellcheck disable=SC2016,SC2329
# Runs platforms/servicenow/setup.sh and teardown.sh against fake_table_api.py, an in-memory fake of
# the ServiceNow Table API, and the Ascend guard rule against stub ServiceNow objects (guard_test.js).
# Nothing reaches a real instance: a curl wrapper sends the scripts' requests to the fake.
#
# Usage: tests/servicenow/run.sh [SCRIPTS_DIR]   (default: platforms/servicenow)
# Needs bash, curl, jq, python3 and node. BASH_BIN picks the bash that runs the scripts (for
# example /bin/bash, the macOS 3.2 default).
set -uo pipefail

# shellcheck source=tests/servicenow/lib.sh
. "$(dirname "$0")/lib.sh"

FULL=(--instance "$INST" --admin-user admin --ascend --ascend-email ascend@example.com --monitor --enable-client-credentials)
setup() { "$BASH_BIN" "$SCRIPTS/setup.sh" "$@" >"$WORK/out" 2>"$WORK/err" </dev/null; }
teardown() { "$BASH_BIN" "$SCRIPTS/teardown.sh" --instance "$INST" --admin-user admin --yes "$@" >"$WORK/out" 2>"$WORK/err" </dev/null; }

# What a complete setup leaves: one of each record, the token switched on, the channel synchronous
# with its prior setting recorded, each OAuth application with a secret, and the roles granted.
installed() {
  state | jq -e '
    def grants($u): [.sys_user_has_role[] | select(.user == $u) | .role] as $ids
      | [.sys_user_role[] | select(.sys_id as $r | $ids | index($r)) | .name];
    def user($l): [.sys_user[] | select(.first_name == "Straiker" and .last_name == $l)];
    (user("Discover") | length) == 1 and (user("Ascend") | length) == 1 and (user("Monitor") | length) == 1
    and (.token_verification | length) == 1
    and (.token_verification[0].description | contains("synchronous before setup: false."))
    and (.message_auth | length) == 1
    and .message_auth[0].inbound_message_verification == .token_verification[0].sys_id
    and .sys_cs_provider_application[0].message_auth == .message_auth[0].sys_id
    and .sys_cs_channel[0].synchronous == "true"
    and (.sys_script | length) == 2
    and (.oauth_entity | length) == 3 and all(.oauth_entity[]; (.client_secret // "") != "")
    and (grants(user("Discover")[0].sys_id) | contains(["snc_read_only", "one_extend_viewer", "sn_nowassist_admin.user"]))
    and (grants(user("Monitor")[0].sys_id) | contains(["snc_read_only", "interaction_admin"]))
  ' >/dev/null
}
# What teardown leaves: none of setup's records, the channel as it was, the provider without auth.
removed() {
  state | jq -e '
    ([.sys_user[] | select(.first_name == "Straiker")] | length) == 0
    and ((.token_verification // []) + (.message_auth // []) + (.sys_script // []) + (.oauth_entity // []) | length) == 0
    and .sys_cs_channel[0].synchronous == "false"
    and .sys_cs_provider_application[0].message_auth == ""
  ' >/dev/null
}

# ── Fresh setup, re-run, teardown ────────────────────────────────────────────
seed
check "fresh setup" setup "${FULL[@]}"
check "fresh setup leaves everything installed" installed
SETUP_WRITES="$(writes)"
state | put_state
check "a re-run succeeds" setup "${FULL[@]}"
check "a re-run makes no writes" test "$(writes)" = 0
state | put_state
check "teardown" teardown
check "teardown removes everything" removed
TEARDOWN_WRITES="$(writes)"

seed
check "fresh setup with --auth password" setup --instance "$INST" --admin-user admin --auth password --ascend --ascend-email ascend@example.com --monitor
check "every password set by an update" test "$(state | jq '[.sys_user[] | select(.first_name == "Straiker") | select((.user_password // "") != "")] | length')" = 3
state | put_state
password_rerun() { setup --instance "$INST" --admin-user admin --auth password --ascend --ascend-email ascend@example.com --monitor && test "$(writes)" = 0; }
check "a password re-run makes no writes" password_rerun

# ── A failure at every write, then a re-run ──────────────────────────────────
# Setup is re-run with --rotate, as its message says when a credential may not have been set.
rerun_setup() { setup "${FULL[@]}" --rotate && installed; }
rerun_teardown() { teardown && removed; }
for k in $(seq 1 "$SETUP_WRITES"); do
  seed
  fail_nth "$k"
  if setup "${FULL[@]}"; then printf 'FAIL  setup with write %s failing should stop\n' "$k"; FAILS=$((FAILS + 1)); continue; fi
  check "setup stopped at write $k/$SETUP_WRITES, then a re-run with --rotate completes it" rerun_setup
done
for k in $(seq 1 "$TEARDOWN_WRITES"); do
  seed
  setup "${FULL[@]}" || { printf 'FAIL  setup before teardown %s\n' "$k"; FAILS=$((FAILS + 1)); continue; }
  state | put_state
  fail_nth "$k"
  if teardown; then printf 'FAIL  teardown with write %s failing should stop\n' "$k"; FAILS=$((FAILS + 1)); continue; fi
  check "teardown stopped at write $k/$TEARDOWN_WRITES, then a re-run completes it" rerun_teardown
done

# ── Refusals ─────────────────────────────────────────────────────────────────
seed 5.0.0
version_refused() { ! setup "${FULL[@]}" && err_has "verified only with 4.4.4" && test "$(writes)" = 0; }
version_allowed() { setup "${FULL[@]}" --allow-unverified-va-version && installed; }
teardown_takes_flag() { teardown --allow-unverified-va-version && removed; }
check "an unverified Virtual Agent API version is refused with no change" version_refused
check "--allow-unverified-va-version goes ahead" version_allowed
check "teardown accepts --allow-unverified-va-version" teardown_takes_flag

seed
add_user e0000000000000000000000000000001 cmdb_sync CMDB Sync
state | put_state
foreign_user_refused() {
  ! setup --instance "$INST" --admin-user admin --auth password --rotate --discover-user cmdb_sync \
    && err_has "not named 'Straiker Discover'" && test "$(writes)" = 0
}
check "an existing user of another shape is not adopted" foreign_user_refused

seed
add_user e0000000000000000000000000000002 straiker_ascend Straiker Ascend ascend@example.com
add_grant e0000000000000000000000000000002 itil true
inherited_role_refused() {
  ! setup "${FULL[@]}" && err_has "holds roles beyond snc_internal: itil" && test "$(state | jq '.oauth_entity // [] | length')" = 0
}
check "an Ascend user with an inherited role is refused before any credential" inherited_role_refused

seed
add_user e0000000000000000000000000000003 straiker_monitor Straiker Monitor
add_grant e0000000000000000000000000000003 straiker_monitor_reader false
state | put_state
monitor_not_widened() {
  ! setup --instance "$INST" --admin-user admin --monitor --rotate && err_has "set up with --monitor-least-privilege" && test "$(writes)" = 0
}
check "a least-privilege monitor is not widened by a forgotten flag" monitor_not_widened

# ── Teardown leftovers ───────────────────────────────────────────────────────
seed
setup --instance "$INST" --admin-user admin --discover-user custom_discover --monitor --monitor-user custom_monitor
setup --instance "$INST" --admin-user admin
edit_state 'del(.sys_user[] | select(.user_name == "straiker_discover"))'
teardown --dry-run
check "teardown removes an OAuth application whose user was deleted by hand" out_has "delete OAuth application 'Straiker Discover (straiker_discover)'.*its user no longer exists"
check "teardown lists setup's users under other names" out_has "user 'custom_discover' (Straiker Discover): setup's shape, under a name teardown was not given. Re-run teardown with --discover-user custom_discover"
check "teardown lists setup's OAuth applications under other names" out_has "OAuth application 'Straiker Monitor (custom_monitor)'"

# ── The guard rule itself ────────────────────────────────────────────────────
ASCEND_ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
MA_ID=dddddddddddddddddddddddddddddddd
for rule in lookup link; do
  {
    printf 'MARK=marker; ASCEND_ID=%s; MA_ID=%s; ASCEND_USER=straiker_ascend; ASCEND_EMAIL=ascend@example.com\n' "$ASCEND_ID" "$MA_ID"
    printf 'LOOKUP_SHAPE="^locked_out=false^active=true"; VA_VERIFIED_VERSION=4.4.4\n'
    sed -n "/IFS= read -r -d '' ${rule}_script <<EOF/,/^EOF\$/p" "$SCRIPTS/setup.sh"
    printf 'printf "%%s" "$%s_script"\n' "$rule"
  } >"$WORK/render-$rule.sh"
  "$BASH_BIN" "$WORK/render-$rule.sh" >"$WORK/$rule.js"
done
node "$HERE/guard_test.js" "$WORK/lookup.js" "$WORK/link.js" "$ASCEND_ID" "$MA_ID" || FAILS=$((FAILS + 1))

printf '\n%s\n' "$([[ $FAILS == 0 ]] && echo 'all passed' || echo "$FAILS FAILED")"
exit "$((FAILS > 0))"
