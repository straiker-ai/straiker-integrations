# shellcheck shell=bash
# jq programs use $ literally (SC2016), and the callers use what is set here (SC2034).
# shellcheck disable=SC2016,SC2034
# Shared by run.sh and run-guardrail.sh, which source it with their arguments: starts the fake Table
# API, puts a curl wrapper that reaches only the fake on PATH, and defines the test helpers.
HERE="$(cd "$(dirname "$0")" && pwd)"
SCRIPTS="${1:-$HERE/../../platforms/servicenow}"
BASH_BIN="${BASH_BIN:-bash}"
INST=https://acme.service-now.com
REAL_CURL="$(command -v curl)"
for c in jq python3 node; do command -v "$c" >/dev/null || { echo "needs $c" >&2; exit 2; }; done

WORK="$(mktemp -d)"
PORT="$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
FAKE="http://127.0.0.1:$PORT"
python3 "$HERE/fake_table_api.py" "$PORT" &
SERVER=$!
trap 'kill "$SERVER" 2>/dev/null; wait "$SERVER" 2>/dev/null; rm -rf "$WORK"' EXIT
for _ in $(seq 1 50); do "$REAL_CURL" -s -o /dev/null "$FAKE/_log" && break; sleep 0.1; done

# The scripts insist on https://<instance>.service-now.com; the wrapper rewrites that to the fake.
mkdir "$WORK/bin"
cat >"$WORK/bin/curl" <<EOF
#!/usr/bin/env bash
args=()
skip=0
for a in "\$@"; do
  if [[ \$skip == 1 ]]; then skip=0; continue; fi
  case "\$a" in --proto) skip=1; continue ;; "$INST"*) a="$FAKE\${a#"$INST"}" ;; esac
  args+=("\$a")
done
exec "$REAL_CURL" --noproxy '*' "\${args[@]}"
EOF
chmod +x "$WORK/bin/curl"
export PATH="$WORK/bin:$PATH" SERVICENOW_ADMIN_PASSWORD=admin-password

FAILS=0
check() { # NAME COMMAND...: passes when the command succeeds
  local name="$1"
  shift
  if "$@"; then printf 'ok    %s\n' "$name"; else printf 'FAIL  %s\n' "$name"; FAILS=$((FAILS + 1)); fi
}
fake() { "$REAL_CURL" -s "$@"; }
state() { fake "$FAKE/_state"; }
put_state() { fake -X POST "$FAKE/_state" -H 'Content-Type: application/json' --data-binary @- >/dev/null; }
edit_state() { state | jq "$@" | put_state; }
writes() { fake "$FAKE/_log" | jq '[.[] | select(startswith("GET") | not)] | length'; }
fail_nth() { fake -X POST "$FAKE/_fail" -d "{\"nth\":$1}" >/dev/null; }
err_has() { grep -q -- "$1" "$WORK/err"; }
out_has() { grep -q -- "$1" "$WORK/out"; }

# An instance before setup: an admin, the roles setup grants, the Virtual Agent API (4.4.4 unless
# given), an asynchronous Bot to Bot channel and its provider application without message auth.
seed() {
  jq -n --arg v "${1:-4.4.4}" '
    def id($p; $n): $p + ("0000000000000000000000000000000" + ($n | tostring))[-31:];
    ["admin", "snc_read_only", "one_extend_viewer", "sn_nowassist_admin.user", "interaction_admin",
     "snc_internal", "itil", "straiker_monitor_reader"] as $roles
    | {
      sys_user: [{sys_id: id("a"; 1), user_name: "admin", active: "true"}],
      sys_user_role: [$roles | to_entries[] | {sys_id: id("b"; .key), name: .value}],
      sys_user_has_role: [{sys_id: id("d"; 1), user: id("a"; 1), role: id("b"; 0), inherited: "false"}],
      sys_scope: [{sys_id: id("5"; 1), scope: "sn_va_as_service", active: "true", version: $v}],
      sys_cs_channel: [{sys_id: id("c"; 1), name: "Bot to Bot", synchronous: "false"}],
      sys_cs_provider_application: [{sys_id: id("f"; 1), name: "VA Bot to Bot Provider Application",
        inbound_id: "ServiceNow", message_auth: ""}]
    }' | put_state
}
role_id() { state | jq -r --arg n "$1" '.sys_user_role[] | select(.name == $n) | .sys_id'; }
add_user() { # SYS_ID USER_NAME FIRST LAST [EMAIL]
  edit_state --arg i "$1" --arg u "$2" --arg f "$3" --arg l "$4" --arg e "${5:-}" '.sys_user += [{sys_id: $i, user_name: $u,
    first_name: $f, last_name: $l, email: $e, web_service_access_only: "true", active: "true", locked_out: "false"}]'
}
add_grant() { # USER_SYS_ID ROLE INHERITED
  edit_state --arg u "$1" --arg r "$(role_id "$2")" --arg h "$3" '.sys_user_has_role += [{sys_id: ("9" + ($u | .[1:])),
    user: $u, role: $r, inherited: $h}]'
}
