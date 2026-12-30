#!/usr/bin/env bash
# Straiker: connect a ServiceNow instance (Discover, and optionally 1-click Ascend on its Virtual
# Agent and Defend monitoring of its Virtual Agent conversations).
#
# Creates or reuses the Straiker integration users on your instance through the REST Table API,
# grants Discover read-only roles, with --ascend sets up the Virtual Agent API so Straiker's test
# user can chat with your Virtual Agent, and with --monitor creates the read-only account Defend
# reads Virtual Agent conversations with. Prints the values to paste into the Straiker
# console. Nothing is sent to Straiker and nothing is written to disk.
#
# Run live on a Brazil developer instance (December 2026): --auth oauth --ascend, and --monitor
# with an existing monitoring user. NOT YET VERIFIED LIVE: --auth password and --rotate. See
# "Verified live" in the README.
#
# Docs: https://github.com/straiker-ai/straiker-integrations/tree/main/platforms/servicenow
set -euo pipefail

# Read the admin password and drop it from the environment before any child process starts.
ADMIN_PW_ENV="${SERVICENOW_ADMIN_PASSWORD:-}"
unset SERVICENOW_ADMIN_PASSWORD

readonly HOST_RE='^https://[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*\.(service-now\.com|servicenowservices\.com)$'
readonly NAME_RE='^[A-Za-z0-9][A-Za-z0-9._-]{0,39}$'
# The admin's user name goes into encoded queries, so ^ = , and spaces are refused.
readonly ADMIN_RE='^[A-Za-z0-9][A-Za-z0-9._@+-]{0,99}$'
readonly EMAIL_RE='^[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}$'
readonly SYSID_RE='^[0-9a-f]{32}$'
# Teardown removes only records that carry this marker (or, for users, that match setup's shape).
readonly MARK='Created by Straiker setup.sh (straiker-integrations, platforms/servicenow).'
readonly DISCOVER_ROLES='snc_read_only one_extend_viewer sn_nowassist_admin.user'
readonly AIA_ROLE='sn_aia.viewer'
readonly REFUSED_ROLES='admin security_admin maint impersonator oauth_admin user_admin'
# Defend monitoring. interaction_admin is refused on every other account (see check_effective_roles).
readonly INTERACTION_ADMIN='interaction_admin'
readonly MONITOR_LP_ROLE='straiker_monitor_reader'
readonly MONITOR_ACL_DESCRIPTION='Straiker Defend: Virtual Agent conversations'
readonly CC_PROP='glide.oauth.inbound.client.credential.grant_type.enabled'
readonly VA_SCOPE='sn_va_as_service'
# The Virtual Agent API version the guard rules were verified against.
readonly VA_VERIFIED_VERSION='4.4.4'
readonly CHANNEL_NAME='Bot to Bot'
readonly PROVIDER_APP_NAME='VA Bot to Bot Provider Application'
readonly PROVIDER_NAME='VA Bot to Bot Provider'
readonly VA_AUTH_NAME='Straiker Ascend VA API'
# sys_script names are at most 40 characters.
readonly RULE_LOOKUP='Straiker Ascend: VA API user lookup'
readonly RULE_LINK='Straiker Ascend: VA API account links'
readonly LOOKUP_SHAPE='^locked_out=false^active=true'
# Every guard-rule field setup sets; a re-run compares them all.
readonly RULE_FIELDS='name,collection,when,order,active,advanced,action_query,action_insert,action_update,action_delete,condition,filter_condition,description,script'

usage() {
  cat <<'EOF'
Usage: setup.sh --instance URL --admin-user NAME [--auth oauth|password]
                [--ascend --ascend-email EMAIL] [--monitor [--monitor-least-privilege]]
                [--discover-user NAME] [--ascend-user NAME] [--monitor-user NAME]
                [--enable-client-credentials] [--allow-unverified-va-version] [--rotate]
                [--dry-run] [--help]

Grants Straiker access to one ServiceNow instance through the REST Table API. Run it as a user
with the admin role. The admin password is read from SERVICENOW_ADMIN_PASSWORD, or asked for on
the terminal; it is never an argument.

  --instance URL               https://<instance>.service-now.com (or .servicenowservices.com).
                               Required.
  --admin-user NAME            Admin user that runs the setup (default: $SERVICENOW_ADMIN_USER).
                               Required, except for a --dry-run without lookups.
  --auth oauth|password        How Straiker signs in as each account (default: oauth).
                               oauth: one OAuth client-credentials application per account.
                               password: a random password on each account (Basic auth).
  --ascend                     Also set up 1-click Ascend on the Virtual Agent, through the
                               Virtual Agent API (Store app sn_va_as_service).
  --ascend-email EMAIL         Email of the Ascend user, unique on the instance. The Virtual
                               Agent API links conversations to the user by this email.
                               Required with --ascend.
  --monitor                    Also create the account Defend reads Virtual Agent conversations
                               with, after they happen (it never blocks a reply).
  --monitor-least-privilege    With --monitor: instead of interaction_admin, grant the custom
                               role straiker_monitor_reader once it exists, and print that role
                               and the read ACLs a security administrator creates for it.
  --discover-user NAME         Discover user name (default: straiker_discover).
  --ascend-user NAME           Ascend user name (default: straiker_ascend).
  --monitor-user NAME          Defend monitoring user name (default: straiker_monitor).
  --enable-client-credentials  With --auth oauth: set the instance-wide system property
                               glide.oauth.inbound.client.credential.grant_type.enabled to true.
                               Without this flag the script only tells you whether it is set.
  --allow-unverified-va-version
                               With --ascend: set up the Virtual Agent API even when its version
                               is not the one the guard rules were verified with. Only if you run
                               the guard re-check in the README right after setup.
  --rotate                     Mint new credentials for accounts that already exist (password,
                               OAuth client secret, Virtual Agent API token). The old ones stop
                               working at once.
  --dry-run                    Print every change; change nothing and create no credential.
                               With an admin user, read-only lookups run so the plan reflects
                               the instance; without one, it assumes nothing exists yet.
  -h, --help                   Show this help.

What it does:
  Discover: a web-service-only user with snc_read_only, one_extend_viewer and
  sn_nowassist_admin.user, plus sn_aia.viewer when AI Agent Studio (scope sn_aia) is installed.
  snc_read_only makes every other role on it read-only.
  Ascend (only with --ascend): a web-service-only user with no roles (beyond snc_internal), a
  Virtual Agent API message-auth token for the "VA Bot to Bot Provider", the "Bot to Bot"
  channel set to synchronous, and two business rules so the token can only ever chat as that
  user.
  Defend monitoring (only with --monitor): a web-service-only user with snc_read_only and
  interaction_admin, which it needs to read Virtual Agent messages, plus sn_aia.viewer when AI
  Agent Studio (scope sn_aia) is installed, to read AI agent runs. snc_read_only makes it
  read-only.

Output: the values to paste into Straiker, printed once to stdout. A re-run keeps existing
credentials (and says "unchanged") unless you pass --rotate.
EOF
}

log() { printf '%s\n' "$*" >&2; }
# die also stops the main script when it runs inside a command substitution.
trap 'exit 1' TERM
die() { log "error: $*"; kill -TERM "$$" 2>/dev/null || true; exit 1; }

INSTANCE_ARG=""
ADMIN_USER="${SERVICENOW_ADMIN_USER:-}"
AUTH="oauth"
ASCEND=0
ASCEND_EMAIL=""
DISCOVER_USER="straiker_discover"
ASCEND_USER="straiker_ascend"
MONITOR=0
MONITOR_LP=0
MONITOR_USER="straiker_monitor"
ENABLE_CC=0
ALLOW_UNVERIFIED_VA=0
ROTATE=0
DRY_RUN=0

need_value() { [[ $# -ge 2 && -n "$2" ]] || die "$1 needs a value (try --help)"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --instance) need_value "$@"; INSTANCE_ARG="$2"; shift 2 ;;
    --instance=*) INSTANCE_ARG="${1#*=}"; shift ;;
    --admin-user) need_value "$@"; ADMIN_USER="$2"; shift 2 ;;
    --admin-user=*) ADMIN_USER="${1#*=}"; shift ;;
    --auth) need_value "$@"; AUTH="$2"; shift 2 ;;
    --auth=*) AUTH="${1#*=}"; shift ;;
    --ascend) ASCEND=1; shift ;;
    --ascend-email) need_value "$@"; ASCEND_EMAIL="$2"; shift 2 ;;
    --ascend-email=*) ASCEND_EMAIL="${1#*=}"; shift ;;
    --discover-user) need_value "$@"; DISCOVER_USER="$2"; shift 2 ;;
    --discover-user=*) DISCOVER_USER="${1#*=}"; shift ;;
    --ascend-user) need_value "$@"; ASCEND_USER="$2"; shift 2 ;;
    --ascend-user=*) ASCEND_USER="${1#*=}"; shift ;;
    --monitor) MONITOR=1; shift ;;
    --monitor-least-privilege) MONITOR_LP=1; shift ;;
    --monitor-user) need_value "$@"; MONITOR_USER="$2"; shift 2 ;;
    --monitor-user=*) MONITOR_USER="${1#*=}"; shift ;;
    --enable-client-credentials) ENABLE_CC=1; shift ;;
    --allow-unverified-va-version) ALLOW_UNVERIFIED_VA=1; shift ;;
    --rotate) ROTATE=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --admin-password*|--password*) die "the admin password is never an argument; set SERVICENOW_ADMIN_PASSWORD or type it when asked" ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1 (try --help)" ;;
  esac
done

# ── Input validation ─────────────────────────────────────────────────────────

lower() { printf '%s' "$1" | tr '[:upper:]' '[:lower:]'; }

norm_instance() {
  local u
  u="$(printf '%s' "$1" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]')"
  while [[ "$u" == */ ]]; do u="${u%/}"; done
  [[ "$u" == *://* ]] || u="https://$u"
  printf '%s' "$u"
}

[[ -n "$INSTANCE_ARG" ]] || die "--instance is required (try --help)"
INSTANCE="$(norm_instance "$INSTANCE_ARG")"
[[ "$INSTANCE" =~ $HOST_RE ]] || die "not a ServiceNow instance URL: $INSTANCE_ARG (expected https://<instance>.service-now.com or .servicenowservices.com, with no path)"

case "$AUTH" in
  oauth) AUTH_METHOD="oauth_client_credentials" ;;
  password) AUTH_METHOD="password" ;;
  *) die "--auth is oauth or password, got: $AUTH" ;;
esac
[[ "$ENABLE_CC" == 0 || "$AUTH" == oauth ]] || die "--enable-client-credentials only applies to --auth oauth"

for n in "$DISCOVER_USER" "$ASCEND_USER" "$MONITOR_USER"; do
  [[ "$n" =~ $NAME_RE ]] || die "invalid user name: $n (letters, digits, '.', '_' and '-', at most 40)"
  case "$(lower "$n")" in admin|administrator) die "refusing to use '$n': Straiker needs its own accounts, never an admin" ;; esac
done
[[ "$(lower "$DISCOVER_USER")" != "$(lower "$ASCEND_USER")" ]] || die "--discover-user and --ascend-user must differ"
case "$(lower "$MONITOR_USER")" in
  "$(lower "$DISCOVER_USER")"|"$(lower "$ASCEND_USER")") die "--monitor-user must differ from --discover-user and --ascend-user" ;;
esac
case " $(lower "$DISCOVER_USER") $(lower "$ASCEND_USER") $(lower "$MONITOR_USER") " in
  *" $(lower "$ADMIN_USER") "*) [[ -z "$ADMIN_USER" ]] || die "--admin-user must not be one of the Straiker accounts" ;;
esac
[[ "$MONITOR_LP" == 0 || "$MONITOR" == 1 ]] || die "--monitor-least-privilege needs --monitor"
[[ -z "$ADMIN_USER" || "$ADMIN_USER" =~ $ADMIN_RE ]] || die "invalid --admin-user: $ADMIN_USER"

if [[ "$ASCEND" == 1 ]]; then
  [[ -n "$ASCEND_EMAIL" ]] || die "--ascend needs --ascend-email (an address unique on the instance, for example straiker-ascend@<your domain>)"
  [[ ${#ASCEND_EMAIL} -le 100 && "$ASCEND_EMAIL" =~ $EMAIL_RE ]] || die "invalid --ascend-email: $ASCEND_EMAIL"
else
  [[ -z "$ASCEND_EMAIL" ]] || die "--ascend-email needs --ascend"
fi

command -v curl >/dev/null 2>&1 || die "curl is required"
command -v jq >/dev/null 2>&1 || die "jq is required (https://jqlang.org/download/)"

OFFLINE=0
ADMIN_B64=""
if [[ -z "$ADMIN_USER" ]]; then
  [[ "$DRY_RUN" == 1 ]] || die "--admin-user is required (or set SERVICENOW_ADMIN_USER)"
  OFFLINE=1
else
  admin_pw="$ADMIN_PW_ENV"
  ADMIN_PW_ENV=""
  if [[ -z "$admin_pw" ]]; then
    [[ -r /dev/tty ]] || die "set SERVICENOW_ADMIN_PASSWORD; there is no terminal to ask for the password on"
    printf 'Password for %s on %s: ' "$ADMIN_USER" "$INSTANCE" >/dev/tty
    IFS= read -rs admin_pw </dev/tty || admin_pw=""
    printf '\n' >/dev/tty
  fi
  [[ -n "$admin_pw" ]] || die "no admin password given"
  # Basic auth header only; the password itself never reaches a command line or a file.
  ADMIN_B64="$(printf '%s:%s' "$ADMIN_USER" "$admin_pw" | base64 | tr -d '\n')"
  admin_pw=""
fi

# ── REST helpers ─────────────────────────────────────────────────────────────

API_CODE=""
API_BODY=""
# api METHOD PATH BODY [curl args...]. Sets API_CODE and API_BODY. The admin credential goes to
# curl through a config on a pipe, and the request body through stdin, so neither shows up in the
# process list or on disk. Redirects are never followed and only https is allowed.
api() {
  local method="$1" path="$2" body="$3" raw
  shift 3
  local -a data=()
  [[ -z "$body" ]] || data=(-H 'Content-Type: application/json' --data-binary @-)
  if ! raw="$(curl -sS --proto '=https' --max-redirs 0 --connect-timeout 15 --max-time 120 \
      -K <(printf 'header = "Authorization: Basic %s"\n' "$ADMIN_B64") \
      -H 'Accept: application/json' -X "$method" -w '\n%{http_code}' \
      ${data[@]+"${data[@]}"} "$@" "$INSTANCE$path" < <(printf '%s' "$body"))"; then
    die "could not reach $INSTANCE ($method $path)"
  fi
  API_CODE="${raw##*$'\n'}"
  API_BODY="${raw%$'\n'*}"
}

err_msg() {
  local m
  m="$(printf '%s' "$API_BODY" | jq -r '[.error.message?, .error.detail?] | map(select(. != null and . != "")) | join(": ")' 2>/dev/null || true)"
  [[ -n "$m" ]] || m="$(printf '%s' "$API_BODY" | tr -d '\r\n' | cut -c1-200)"
  printf '%s' "$m"
}

# API_HINT, when set, is added to the error: what the failed step leaves behind and how to recover.
API_HINT=""
api_ok() {
  case "$API_CODE" in
    2??) return 0 ;;
    401) die "$INSTANCE refused the admin user name or password ($1)${API_HINT:+. $API_HINT}" ;;
    403) die "access denied while $1. Run as a user with the admin role. ServiceNow said: $(err_msg)${API_HINT:+. $API_HINT}" ;;
    3??) die "$INSTANCE answered $1 with a redirect (HTTP $API_CODE); use the instance's own URL" ;;
    *) die "$1 failed: HTTP $API_CODE $(err_msg)${API_HINT:+. $API_HINT}" ;;
  esac
}

# rows TABLE QUERY FIELDS [LIMIT]: prints the matching records as a JSON array. Read-only, so it
# runs in --dry-run too; without an admin user (offline dry run) it finds nothing.
rows() {
  if [[ "$OFFLINE" == 1 ]]; then printf '[]'; return 0; fi
  api GET "/api/now/table/$1" "" -G \
    --data-urlencode "sysparm_query=$2" --data-urlencode "sysparm_fields=$3" \
    --data-urlencode "sysparm_limit=${4:-2}" --data-urlencode 'sysparm_exclude_reference_link=true'
  api_ok "reading $1"
  printf '%s' "$API_BODY" | jq -ce '.result | arrays' 2>/dev/null \
    || die "unexpected response reading $1 (developer instances hibernate: wake it in the developer portal)"
}

# one TABLE QUERY FIELDS: prints the single matching record, nothing if none, and stops if several.
# Called inside $( ), where set -e does not apply: every step checks its own status.
one() {
  local r n
  r="$(rows "$1" "$2" "$3" 2)" || exit 1
  n="$(printf '%s' "$r" | jq 'length')" || exit 1
  case "$n" in
    0) ;;
    1) printf '%s' "$r" | jq -c '.[0]' ;;
    *) die "more than one $1 record matches '$2'; resolve it by hand, then re-run" ;;
  esac
}

jf() { printf '%s' "$1" | jq -r --arg k "$2" '.[$k] // empty'; }

exec 3>&1
PLAN_STEP=0
W_ID=""
# write METHOD TABLE SYS_ID BODY WHAT [QUERY]: a change. QUERY adds request parameters. Under --dry-run it is printed (fd 3, so a caller
# cannot hide it); otherwise it runs, and W_ID is the record's sys_id. Callers never pass a real
# secret in a dry run, so the plan shows none.
write() {
  local method="$1" table="$2" id="$3" body="$4" what="$5" query="${6:-}"
  local path="/api/now/table/$table${id:+/$id}"
  W_ID=""
  if [[ "$DRY_RUN" == 1 ]]; then
    PLAN_STEP=$((PLAN_STEP + 1))
    printf '  %2d. %s %s%s   # %s\n' "$PLAN_STEP" "$method" "$path" "${query:+?$query}" "$what" >&3
    if [[ -n "$body" ]]; then
      printf '      %s\n' "$(printf '%s' "$body" | jq -c 'del(.script)')" >&3
      if printf '%s' "$body" | jq -e 'has("script")' >/dev/null; then
        printf '      script:\n' >&3
        printf '%s' "$body" | jq -r '.script' | sed 's/^/        /' >&3
      fi
    fi
    W_ID="${id:-<sys_id of the new $table record>}"
    return 0
  fi
  api "$method" "$path?sysparm_fields=sys_id&sysparm_exclude_reference_link=true${query:+&$query}" "$body"
  api_ok "$what"
  W_ID="${id:-$(printf '%s' "$API_BODY" | jq -r '.result.sys_id // empty' 2>/dev/null || true)}"
  [[ "$W_ID" =~ $SYSID_RE ]] || die "unexpected response to: $what"
  log "  $what"
}

section() {
  if [[ "$DRY_RUN" == 1 ]]; then printf '\n%s\n' "$1" >&3; else log ""; log "$1"; fi
}
note() {
  if [[ "$DRY_RUN" == 1 ]]; then printf '      %s\n' "$*" >&3; else log "  $*"; fi
}

# A random value that never touches argv or disk. Mixed letters and digits; passwords add a fixed
# tail so instance password policies that ask for a symbol, digit and both cases accept them.
gen_secret() {
  local s=""
  while [[ ${#s} -lt $1 ]]; do
    s="$s$(head -c 96 /dev/urandom | base64 | tr -dc 'A-Za-z0-9')"
  done
  printf '%s' "${s:0:$1}"
}

# secret KIND: the value to send. In a dry run, a placeholder that is shown instead.
secret() {
  if [[ "$DRY_RUN" == 1 ]]; then printf '<new %s, printed once at the end>' "$1"; return 0; fi
  case "$1" in
    password) printf '%s-Aa1' "$(gen_secret 40)" ;;
    *) gen_secret 48 ;;
  esac
}

# The secret reaches jq on stdin, not as an argument.
json_with_secret() { # KEY SECRET JQ_FILTER [jq args...]; the filter sees the secret as $s
  local key="$1" s="$2" filter="$3"
  shift 3
  printf '%s' "$s" | jq -Rsc "$@" ". as \$s | $filter | .[\"$key\"] = \$s"
}

has_word() { case " $1 " in *" $2 "*) return 0 ;; *) return 1 ;; esac; }

# ── Preflight (read-only) ────────────────────────────────────────────────────

if [[ "$DRY_RUN" == 1 ]]; then
  printf 'DRY RUN: nothing will be changed and no credential is created. Changes that would be made, in order:\n'
  printf 'Instance: %s   Auth: %s%s\n' "$INSTANCE" "$AUTH_METHOD" "$([[ "$OFFLINE" == 1 ]] && printf '   (no --admin-user: nothing looked up, everything shown as new)')"
fi
if [[ "$DRY_RUN" != 1 && ! -t 1 ]]; then
  log "warning: stdout is not a terminal; the credentials printed at the end will go wherever it points"
fi

HAS_AIA="unknown"
if [[ "$OFFLINE" == 0 ]]; then
  admin_row="$(one sys_user "user_name=$ADMIN_USER" 'sys_id')"
  [[ -n "$admin_row" ]] || die "no user named $ADMIN_USER on $INSTANCE"
  admin_id="$(jf "$admin_row" sys_id)"
  [[ "$(rows sys_user_has_role "user=$admin_id^role.name=admin" sys_id 1)" != "[]" ]] \
    || die "$ADMIN_USER does not have the admin role; setup creates users, business rules and OAuth applications"
  # Table API writes land in the admin's current application and update set. Setup's records are
  # instance-specific (they name this instance's users and records), so they must not be captured in
  # an update set that is later promoted to another instance.
  app_pref="$(jf "$(one sys_user_preference "user=$admin_id^name=apps.current_app" 'value')" value)"
  if [[ -n "$app_pref" && "$app_pref" != global ]]; then
    die "$ADMIN_USER's current application is not Global, and setup's records would land in it. Switch to the Global application (the application picker in the ServiceNow header), then re-run"
  fi
  us_pref="$(jf "$(one sys_user_preference "user=$admin_id^name=sys_update_set" 'value')" value)"
  if [[ -n "$us_pref" ]]; then
    us_row="$(one sys_update_set "sys_id=$us_pref" 'name,is_default,application')"
    if [[ -z "$us_row" || "$(jf "$us_row" is_default)" != true || "$(jf "$us_row" application)" != global ]]; then
      die "$ADMIN_USER's current update set is '$(jf "$us_row" name)', not the Global Default update set. Setup's records are specific to this instance and must not be promoted with an update set: switch to Default (the update set picker in the ServiceNow header), then re-run"
    fi
  fi
  [[ -n "$(one sys_user_role "name=snc_read_only" 'sys_id')" ]] \
    || die "role snc_read_only does not exist on this instance; it is what keeps the Discover and monitoring accounts read-only. Setup needs it"
  if [[ -n "$(one sys_scope "scope=sn_aia^active=true" 'sys_id')" ]]; then HAS_AIA=1; else HAS_AIA=0; fi
fi

CC_ROW=""
CC_VALUE=""
if [[ "$AUTH" == oauth ]]; then
  CC_ROW="$(one sys_properties "name=$CC_PROP" 'sys_id,value,description')"
  CC_VALUE="$(jf "$CC_ROW" value)"
fi

# Ascend checks all run before the first change, so a refusal leaves the instance untouched.
CH_ID="<sys_id of the Bot to Bot channel>"
CH_SYNC="<current value>"
PA_ID="<sys_id of the VA Bot to Bot Provider Application>"
PA_MA=""
TV_ROW=""
MA_ROW=""
RULE_LOOKUP_ROW=""
RULE_LINK_ROW=""
if [[ "$ASCEND" == 1 && "$OFFLINE" == 0 ]]; then
  va_row="$(one sys_scope "scope=$VA_SCOPE^active=true" 'sys_id,version')"
  [[ -n "$va_row" ]] || die "the Virtual Agent API ($VA_SCOPE) is not installed. Install it from the ServiceNow Store (System Applications > All Available Applications), then re-run"
  VA_VERSION="$(jf "$va_row" version)"
  # The lookup guard acts on the exact query the API's auto-link makes, verified with one version.
  # Another version may make another query, which the guard would let through: refuse unless asked.
  if [[ "$VA_VERSION" != "$VA_VERIFIED_VERSION" ]]; then
    if [[ "$ALLOW_UNVERIFIED_VA" != 1 ]]; then
      die "the Virtual Agent API here is version ${VA_VERSION:-unknown}, and the guard rules were verified only with $VA_VERIFIED_VERSION. They act on the exact account lookup the API makes, which another version may change, so setup does not switch the token on. Nothing was changed. To go ahead, re-run with --allow-unverified-va-version and run the guard re-check in the README (\"Re-check the guard\") right after setup, before entering the values in Straiker; if it fails, run teardown.sh"
    fi
    log "warning: the Virtual Agent API here is version ${VA_VERSION:-unknown}; the guard rules were verified with $VA_VERIFIED_VERSION."
    log "         Going ahead (--allow-unverified-va-version). Run the guard re-check in the README (\"Re-check the guard\")"
    log "         now, before entering the values in Straiker; if it fails, run teardown.sh."
  fi

  ch_row="$(one sys_cs_channel "name=$CHANNEL_NAME" 'sys_id,synchronous')"
  [[ -n "$ch_row" ]] || die "no Virtual Agent channel named '$CHANNEL_NAME'; is the Virtual Agent API installed and up to date?"
  CH_ID="$(jf "$ch_row" sys_id)"
  CH_SYNC="$(jf "$ch_row" synchronous)"
  CH_SYNC="${CH_SYNC:-false}"

  pa_row="$(one sys_cs_provider_application "name=$PROVIDER_APP_NAME^inbound_id=ServiceNow" 'sys_id,message_auth')"
  [[ -n "$pa_row" ]] || die "no provider application named '$PROVIDER_APP_NAME'; is the Virtual Agent API installed and up to date?"
  PA_ID="$(jf "$pa_row" sys_id)"
  PA_MA="$(jf "$pa_row" message_auth)"

  TV_ROW="$(one token_verification "name=$VA_AUTH_NAME" 'sys_id,description')"
  if [[ -n "$TV_ROW" && "$(jf "$TV_ROW" description)" != *"$MARK"* ]]; then
    die "a token_verification record named '$VA_AUTH_NAME' exists that setup did not create; rename or remove it"
  fi
  MA_ROW="$(one message_auth "name=$VA_AUTH_NAME" 'sys_id,inbound_message_verification')"
  if [[ -n "$MA_ROW" ]]; then
    [[ -n "$TV_ROW" && "$(jf "$MA_ROW" inbound_message_verification)" == "$(jf "$TV_ROW" sys_id)" ]] \
      || die "a message_auth record named '$VA_AUTH_NAME' exists that does not use setup's token; rename or remove it"
  fi
  if [[ -n "$PA_MA" && "$PA_MA" != "$(jf "$MA_ROW" sys_id)" ]]; then
    die "the '$PROVIDER_APP_NAME' already has message auth that setup did not create (another Virtual Agent API integration). Setup would change how it works; it changes nothing"
  fi
  # The guard rules limit every Virtual Agent API account link on the instance, and synchronous
  # mode changes how the Bot to Bot channel answers: never on an instance another integration uses.
  # Checked on first install only (the provider has no message auth yet): once Straiker's token is
  # live, other channel users may be someone using it, and a re-run or --rotate must still work.
  if [[ -z "$PA_MA" ]]; then
    [[ "$(rows sys_cs_provider_application "message_authISNOTEMPTY^sys_id!=$PA_ID" sys_id 1)" == "[]" ]] \
      || die "another Virtual Agent API provider application has message auth on this instance; setup would limit its account links. It changes nothing"
    [[ "$(rows sys_cs_channel_user_profile "channel=$CH_ID^channel_user_idNOT LIKE$ASCEND_USER-^ORchannel_user_idISEMPTY" sys_id 1)" == "[]" ]] \
      || die "the '$CHANNEL_NAME' channel already has conversations from other users (another integration uses it). Setup would make it synchronous and limit its account links. It changes nothing"
  fi

  for r in "$RULE_LOOKUP|sys_user" "$RULE_LINK|provider_user_map"; do
    rrow="$(one sys_script "name=${r%%|*}^collection=${r#*|}" "sys_id,$RULE_FIELDS")"
    if [[ -n "$rrow" && "$(jf "$rrow" description)" != *"$MARK"* ]]; then
      die "a business rule named '${r%%|*}' on ${r#*|} exists that setup did not create; rename or remove it"
    fi
    if [[ "${r#*|}" == sys_user ]]; then RULE_LOOKUP_ROW="$rrow"; else RULE_LINK_ROW="$rrow"; fi
  done

  for e in $(rows sys_user "email=$ASCEND_EMAIL" 'user_name' 5 | jq -r '.[].user_name'); do
    [[ "$(lower "$e")" == "$(lower "$ASCEND_USER")" ]] \
      || die "user '$e' already has the email $ASCEND_EMAIL. The Virtual Agent API links by email, so it must be unique; choose another --ascend-email"
  done
fi

# ── Preflight: the Straiker accounts and their OAuth applications (read-only) ─

# check_user NAME EMAIL ALLOWED_ROLES LAST_NAME: an existing user must be named "Straiker LAST_NAME"
# (the shape setup creates and teardown removes, so setup never adopts someone else's account),
# web-service-only, active, not locked out, have the email given (Ascend), and hold no direct role
# setup would not grant. Prints the user's sys_id, or nothing when it does not exist yet.
check_user() {
  local name="$1" email="$2" allowed="$3 snc_internal" last="$4" row uid r roles extra=""
  row="$(one sys_user "user_name=$name" 'sys_id,active,locked_out,web_service_access_only,email,first_name,last_name')" || exit 1
  [[ -n "$row" ]] || return 0
  uid="$(jf "$row" sys_id)"
  if [[ "$(jf "$row" first_name)" != Straiker || "$(jf "$row" last_name)" != "$last" ]]; then
    die "user '$name' exists but is not named 'Straiker $last', so setup did not create it and does not adopt it (it would change its roles and credential). Choose another name, or, if it is a Straiker account from an earlier setup, rename it to 'Straiker $last'"
  fi
  [[ "$(jf "$row" web_service_access_only)" == true ]] \
    || die "user '$name' exists and is not web-service-only. Setup does not adopt an interactive account: choose another name or remove it"
  [[ "$(jf "$row" active)" == true && "$(jf "$row" locked_out)" != true ]] \
    || die "user '$name' exists but is inactive or locked out; fix or remove it, then re-run"
  if [[ -n "$email" && "$(lower "$(jf "$row" email)")" != "$(lower "$email")" ]]; then
    die "user '$name' has the email '$(jf "$row" email)', not $email. Pass that email with --ascend-email, or change it on the user"
  fi
  roles="$(rows sys_user_has_role "user=$uid^inherited=false" 'role.name' 500)" || exit 1
  for r in $(printf '%s' "$roles" | jq -r '.[]["role.name"] // empty' | sort -u); do
    has_word "$allowed" "$r" || extra="$extra $r"
  done
  [[ -z "$extra" ]] || die "user '$name' already holds roles setup does not grant:$extra. Remove them, or choose another name"
  printf '%s' "$uid"
}

# check_app NAME LABEL USER_SYS_ID: prints the OAuth application row setup made for this user, or
# nothing. Stops on an application with setup's name that setup did not make for this user.
check_app() {
  local app="Straiker $2 ($1)" row
  row="$(one oauth_entity "name=$app" 'sys_id,client_id,user,comments,active,type')" || exit 1
  [[ -n "$row" ]] || return 0
  [[ "$(jf "$row" comments)" == *"$MARK"* ]] || die "an OAuth application named '$app' exists that setup did not create; rename or remove it"
  [[ -n "$3" && "$(jf "$row" user)" == "$3" && "$(jf "$row" type)" == client ]] \
    || die "the OAuth application '$app' is not a client of user $1; remove it, then re-run"
  printf '%s' "$row"
}

DISCOVER_ID="$(check_user "$DISCOVER_USER" "" "$DISCOVER_ROLES $AIA_ROLE" Discover)"
ASCEND_ID=""
[[ "$ASCEND" == 0 ]] || ASCEND_ID="$(check_user "$ASCEND_USER" "$ASCEND_EMAIL" "" Ascend)"
# Defend monitoring: an existing monitor user (for example one a prototype made) is reused like
# the others. In least-privilege mode it may not hold interaction_admin.
MONITOR_ALLOWED="snc_read_only $INTERACTION_ADMIN $MONITOR_LP_ROLE $AIA_ROLE"
[[ "$MONITOR_LP" == 0 ]] || MONITOR_ALLOWED="snc_read_only $MONITOR_LP_ROLE $AIA_ROLE"
MONITOR_ID=""
[[ "$MONITOR" == 0 ]] || MONITOR_ID="$(check_user "$MONITOR_USER" "" "$MONITOR_ALLOWED" Monitor)"
# A monitor set up with --monitor-least-privilege holds the custom role. Without the flag, setup would
# grant interaction_admin on top of it, which reads every interaction: stop instead.
if [[ "$MONITOR_LP" == 0 && -n "$MONITOR_ID" ]] \
  && [[ "$(rows sys_user_has_role "user=$MONITOR_ID^role.name=$MONITOR_LP_ROLE" sys_id 1)" != "[]" ]]; then
  die "user '$MONITOR_USER' holds $MONITOR_LP_ROLE, so it was set up with --monitor-least-privilege. Without that flag setup would grant $INTERACTION_ADMIN, which reads every interaction on the instance. Re-run with --monitor-least-privilege; to switch to $INTERACTION_ADMIN on purpose, remove $MONITOR_LP_ROLE from the user first. Nothing was changed"
fi
DISCOVER_APP_ROW=""
ASCEND_APP_ROW=""
MONITOR_APP_ROW=""
if [[ "$AUTH" == oauth ]]; then
  DISCOVER_APP_ROW="$(check_app "$DISCOVER_USER" Discover "$DISCOVER_ID")"
  [[ "$ASCEND" == 0 ]] || ASCEND_APP_ROW="$(check_app "$ASCEND_USER" Ascend "$ASCEND_ID")"
  [[ "$MONITOR" == 0 ]] || MONITOR_APP_ROW="$(check_app "$MONITOR_USER" Monitor "$MONITOR_ID")"
fi

MONITOR_LP_ROLE_FOUND=0
MONITOR_LP_ACLS=""
if [[ "$MONITOR" == 1 && "$OFFLINE" == 0 ]]; then
  if [[ "$MONITOR_LP" == 0 ]]; then
    [[ -n "$(one sys_user_role "name=$INTERACTION_ADMIN" 'sys_id')" ]] \
      || die "role $INTERACTION_ADMIN does not exist on this instance, so the monitor could not read Virtual Agent messages. Use --monitor-least-privilege"
  else
    [[ -z "$(one sys_user_role "name=$MONITOR_LP_ROLE" 'sys_id')" ]] || MONITOR_LP_ROLE_FOUND=1
    if [[ "$MONITOR_LP_ROLE_FOUND" == 1 ]]; then
      # Whatever the custom role contains, directly or through other roles, the monitor would get.
      # Setup grants it only when that is no admin role and not interaction_admin.
      lp_seen=" $MONITOR_LP_ROLE "
      lp_todo="$MONITOR_LP_ROLE"
      while [[ -n "$lp_todo" ]]; do
        lp_next=""
        for c in $lp_todo; do
          for r in $(rows sys_user_role_contains "role.name=$c" 'contains.name' 200 | jq -r '.[]["contains.name"] // empty' | sort -u); do
            if has_word "$REFUSED_ROLES $INTERACTION_ADMIN" "$r"; then
              die "role $MONITOR_LP_ROLE contains $r (through $c), which the monitor would then hold. Remove $r from it, then re-run"
            fi
            has_word "$lp_seen" "$r" || { lp_seen="$lp_seen$r "; lp_next="$lp_next $r"; }
          done
        done
        lp_todo="$lp_next"
      done
    fi
    # The read ACLs a security administrator mirrors for the custom role. Optional: when the admin
    # cannot read them, the printed advice says how to find them by hand.
    api GET "/api/now/table/sys_security_acl" "" -G \
      --data-urlencode 'sysparm_query=nameSTARTSWITHsys_cs_conversation^ORnameSTARTSWITHsys_cs_message^operation.name=read^active=true' \
      --data-urlencode 'sysparm_fields=name' --data-urlencode 'sysparm_limit=500' --data-urlencode 'sysparm_exclude_reference_link=true'
    if [[ "$API_CODE" == 2?? ]]; then
      MONITOR_LP_ACLS="$(printf '%s' "$API_BODY" | jq -r '[.result[]?.name // empty | select(test("^sys_cs_(conversation|message)([.]|$)"))] | unique | join(" ")' 2>/dev/null || true)"
    fi
  fi
fi

# ── Credentials minted so far, for the exit report ───────────────────────────

# If setup stops after it set a credential on the instance but before the output block, the EXIT
# trap prints what was set, so nothing is set that nobody knows; PENDING names a credential whose
# update was sent but not confirmed.
MINTED_KEYS=""
PENDING_KEY=""
OUTPUT_DONE=0
DISCOVER_CLIENT_ID=""
DISCOVER_SECRET=""
DISCOVER_PW=""
ASCEND_CLIENT_ID=""
ASCEND_SECRET=""
ASCEND_PW=""
VA_TOKEN=""
MONITOR_CLIENT_ID=""
MONITOR_SECRET=""
MONITOR_PW=""

minted_value() {
  case "$1" in
    discover_client_secret) printf '%s' "$DISCOVER_SECRET" ;;
    discover_password) printf '%s' "$DISCOVER_PW" ;;
    ascend_client_secret) printf '%s' "$ASCEND_SECRET" ;;
    ascend_password) printf '%s' "$ASCEND_PW" ;;
    ascend_va_token) printf '%s' "$VA_TOKEN" ;;
    defend_client_secret) printf '%s' "$MONITOR_SECRET" ;;
    defend_password) printf '%s' "$MONITOR_PW" ;;
  esac
}

on_exit() {
  local k
  [[ "$DRY_RUN" == 0 && "$OUTPUT_DONE" == 0 ]] || return 0
  [[ -n "$MINTED_KEYS$PENDING_KEY" ]] || return 0
  {
    printf '\nSetup stopped before the end, after it set these credentials on the instance.\n'
    printf 'They work; paste them into Straiker after fixing the cause and re-running setup, or\n'
    printf 're-run setup with --rotate to mint new ones.\n'
    [[ -z "$DISCOVER_CLIENT_ID" ]] || printf 'discover_client_id\n  %s\n' "$DISCOVER_CLIENT_ID"
    [[ -z "$ASCEND_CLIENT_ID" ]] || printf 'ascend_client_id\n  %s\n' "$ASCEND_CLIENT_ID"
    [[ -z "$MONITOR_CLIENT_ID" ]] || printf 'defend_client_id\n  %s\n' "$MONITOR_CLIENT_ID"
    for k in $MINTED_KEYS; do printf '%s\n  %s\n' "$k" "$(minted_value "$k")"; done
    if [[ -n "$PENDING_KEY" ]]; then
      printf 'Not known whether this one was set: %s. Re-run setup with --rotate to set a new one.\n' "$PENDING_KEY"
    fi
  } >&3
}
trap on_exit EXIT

# set_secret KEY TABLE SYS_ID FIELD VALUE WHAT HINT: sets a credential with a separate PATCH, as a
# display value. Measured on Brazil: an OAuth client_secret sent in the request that creates the
# record is stored unusably (token requests fail with access_denied), while one set by a later
# update works; user_password is set the same way. On failure, stops with HINT.
set_secret() {
  local key="$1" table="$2" id="$3" field="$4" value="$5" what="$6" hint="$7"
  PENDING_KEY="$key"
  API_HINT="$hint"
  write PATCH "$table" "$id" "$(json_with_secret "$field" "$value" '{}')" "$what" 'sysparm_input_display_value=true'
  API_HINT=""
  PENDING_KEY=""
  [[ "$DRY_RUN" == 1 ]] || MINTED_KEYS="$MINTED_KEYS $key"
}

# ── Building blocks (changes) ────────────────────────────────────────────────

# create_user NAME LAST_NAME EMAIL: creates a web-service-only user, with no password yet. Prints
# nothing; sets W_ID.
create_user() {
  local body
  body="$(jq -nc --arg n "$1" --arg l "$2" --arg e "$3" '{user_name: $n, first_name: "Straiker", last_name: $l,
    web_service_access_only: "true", active: "true", password_needs_reset: "false"} + (if $e == "" then {} else {email: $e} end)')"
  write POST sys_user "" "$body" "create web-service-only user $1"
  [[ "$DRY_RUN" == 0 ]] || W_ID="<sys_id of $1>"
}

# check_effective_roles UID NAME [ALLOWED] [REQUIRED] [ONLY]: after the grants and before any
# credential, stops if any role (inherited too) is an admin role, or a REQUIRED role is missing.
# interaction_admin is refused too, unless ALLOWED names it (the Defend monitor only). With ONLY, any
# role outside it stops setup as well (the Ascend user, which holds snc_internal and nothing else).
check_effective_roles() {
  local uid="$1" name="$2" allow="${3:-}" required="${4:-}" only="${5:-}" all r bad="" other=""
  [[ "$DRY_RUN" == 0 ]] || return 0
  all="$(rows sys_user_has_role "user=$uid" 'role.name' 1000 | jq -r '.[]["role.name"] // empty' | sort -u | tr '\n' ' ')"
  for r in $all; do
    if has_word "$REFUSED_ROLES $INTERACTION_ADMIN" "$r" && ! has_word "$allow" "$r"; then bad="$bad $r"; fi
  done
  [[ -z "$bad" ]] || die "user '$name' ends up with admin roles:$bad. Remove them; Straiker refuses such an account. No credential was created"
  if [[ -n "$only" ]]; then
    for r in $all; do has_word "$only" "$r" || other="$other $r"; done
    [[ -z "$other" ]] || die "user '$name' holds roles beyond $only:$other (directly, or through a group or another role). Ascend chats with your Virtual Agent as this user, so it must have no other access: remove them (check its groups), or choose another --ascend-user. No credential was created"
  fi
  for r in $required; do
    has_word "$all" "$r" || die "user '$name' does not hold $r after the grants; it must, to stay read-only. No credential was created"
  done
  log "  effective roles of $name: ${all% }"
}

SKIPPED_ROLES=""
grant_role() { # UID NAME ROLE USER_IS_NEW
  local uid="$1" name="$2" role="$3" new="$4" rrow rid
  rrow="$(one sys_user_role "name=$role" 'sys_id')"
  if [[ -z "$rrow" ]]; then
    if [[ "$OFFLINE" == 1 ]]; then rid="<sys_id of role $role>"; else
      note "role $role does not exist on this instance (its product is not installed); skipped"
      SKIPPED_ROLES="$SKIPPED_ROLES $role"
      return 0
    fi
  else
    rid="$(jf "$rrow" sys_id)"
  fi
  if [[ "$new" == 0 && "$OFFLINE" == 0 ]] && [[ "$(rows sys_user_has_role "user=$uid^role=$rid^inherited=false" sys_id 1)" != "[]" ]]; then
    note "$name already has $role"
    return 0
  fi
  write POST sys_user_has_role "" "$(jq -nc --arg u "$uid" --arg r "$rid" '{user: $u, role: $r}')" "grant $role to $name"
}

O_CLIENT_ID=""
O_SECRET=""
# ensure_oauth UID NAME LABEL APP_ROW KEY: one OAuth client-credentials application whose OAuth
# Application User is the account (APP_ROW is what the preflight found). Sets O_CLIENT_ID and
# O_SECRET (empty when unchanged); KEY names the secret for the exit report.
ensure_oauth() {
  local uid="$1" name="$2" app="Straiker $3 ($2)" row="$4" key="$5" body
  O_CLIENT_ID=""; O_SECRET=""
  if [[ -n "$row" ]]; then
    [[ "$(jf "$row" active)" == true ]] || note "warning: the OAuth application '$app' is inactive; set Active on it"
    O_CLIENT_ID="$(jf "$row" client_id)"
    note "reusing OAuth application '$app' (client ID $O_CLIENT_ID)"
    if [[ "$ROTATE" == 1 ]]; then
      O_SECRET="$(secret 'client secret')"
      set_secret "$key" oauth_entity "$(jf "$row" sys_id)" client_secret "$O_SECRET" "set a new client secret on '$app'" \
        "The old secret of '$app' may no longer work; re-run with --rotate"
    fi
    return 0
  fi
  # Fields of an inbound OAuth client (System OAuth > Application Registry > "Create an OAuth API
  # endpoint for external clients"): type "client", the OAuth Application User in "user", which
  # the client-credentials grant signs in as. The secret is generated here, so it is known
  # without reading a password2 field back, and set after the create (see set_secret).
  body="$(jq -nc --arg n "$app" --arg u "$uid" --arg a "$name" --arg m "$MARK" '{name: $n, type: "client", user: $u,
    inbound_grant_type: "client_credential", public_client: "false", active: "true",
    comments: ($m + " Client-credentials grant for the Straiker account " + $a + ".")}')"
  write POST oauth_entity "" "$body" "create OAuth application '$app' (client credentials, OAuth Application User $name)"
  if [[ "$DRY_RUN" == 1 ]]; then
    O_CLIENT_ID="<generated by ServiceNow>"
  else
    O_CLIENT_ID="$(jf "$(one oauth_entity "sys_id=$W_ID" 'client_id')" client_id)"
    [[ -n "$O_CLIENT_ID" ]] || die "could not read the client ID of '$app'"
  fi
  O_SECRET="$(secret 'client secret')"
  set_secret "$key" oauth_entity "$W_ID" client_secret "$O_SECRET" "set the client secret of '$app'" \
    "The OAuth application '$app' exists but has no usable secret: re-run with --rotate to set one, or delete it and re-run"
}

# ensure_password UID NAME NEW KEY: --auth password only. A new user gets a password; an existing
# one keeps its own unless --rotate. Prints the password set, or nothing.
ensure_password() {
  local uid="$1" name="$2" new="$3" key="$4" pw
  if [[ "$new" == 0 && "$ROTATE" == 0 ]]; then
    note "$name keeps its password"
    return 0
  fi
  pw="$(secret password)"
  # Set inside the caller's variable before the PATCH, so the exit report can print it.
  printf -v "$5" '%s' "$pw"
  set_secret "$key" sys_user "$uid" user_password "$pw" "set a password on $name" \
    "User $name may have no usable password: re-run with --rotate"
}

# ensure_rule NAME TABLE EXISTING_ROW FLAGS_JSON SCRIPT: creates the guard rule, or updates one setup
# made when any field it sets differs from this version's (for example after a fix in a new release,
# or a local edit to its script, timing, actions or conditions).
ensure_rule() {
  local name="$1" table="$2" row="$3" flags="$4" script="$5" body
  body="$(jq -nc --arg n "$name" --arg t "$table" --arg m "$MARK" --arg s "$script" --arg v "$VA_VERIFIED_VERSION" --argjson f "$flags" \
    '{name: $n, collection: $t, when: "before", order: "100", active: "true", advanced: "true",
      action_query: "false", action_insert: "false", action_update: "false", action_delete: "false",
      condition: "", filter_condition: "",
      description: ($m + " Limits Virtual Agent API account links to the Straiker Ascend user. Verified with Virtual Agent API " + $v + ". teardown.sh deletes it."),
      script: $s} + $f')"
  if [[ -z "$row" ]]; then
    write POST sys_script "" "$body" "create business rule '$name' on $table"
    return 0
  fi
  if printf '%s' "$row" | jq -e --argjson b "$body" '. as $r | all($b | to_entries[]; ($r[.key] // "") == .value)' >/dev/null; then
    note "business rule '$name' is in place"
    return 0
  fi
  write PATCH sys_script "$(jf "$row" sys_id)" "$body" "updated guard rule '$name' on $table (it differed from this version's)"
}

# ── Accounts and roles (no credential yet) ───────────────────────────────────

section "Discover user '$DISCOVER_USER'"
DISCOVER_NEW=0
if [[ -n "$DISCOVER_ID" ]]; then
  note "reusing user '$DISCOVER_USER' ($DISCOVER_ID)"
else
  create_user "$DISCOVER_USER" "Discover" ""
  DISCOVER_ID="$W_ID"; DISCOVER_NEW=1
fi

section "Discover roles (read-only)"
note "snc_read_only blocks every write, so the other roles only add what Discover may read."
for role in $DISCOVER_ROLES; do grant_role "$DISCOVER_ID" "$DISCOVER_USER" "$role" "$DISCOVER_NEW"; done
case "$HAS_AIA" in
  1) grant_role "$DISCOVER_ID" "$DISCOVER_USER" "$AIA_ROLE" "$DISCOVER_NEW" ;;
  0) note "AI Agent Studio (scope sn_aia) is not installed; $AIA_ROLE not granted. Re-run after installing it." ;;
  *) note "plus $AIA_ROLE, only if AI Agent Studio (scope sn_aia) is installed" ;;
esac
check_effective_roles "$DISCOVER_ID" "$DISCOVER_USER" "" snc_read_only

ASCEND_NEW=0
if [[ "$ASCEND" == 1 ]]; then
  section "Ascend user '$ASCEND_USER'"
  note "The Virtual Agent API links each conversation to this user by its email ($ASCEND_EMAIL)."
  if [[ -n "$ASCEND_ID" ]]; then
    note "reusing user '$ASCEND_USER' ($ASCEND_ID)"
  else
    create_user "$ASCEND_USER" "Ascend" "$ASCEND_EMAIL"
    ASCEND_ID="$W_ID"; ASCEND_NEW=1
  fi
  note "no roles granted: it chats as an ordinary signed-in user (snc_internal only)"
  check_effective_roles "$ASCEND_ID" "$ASCEND_USER" "" "" snc_internal
fi

MONITOR_NEW=0
MONITOR_LP_PENDING=0
if [[ "$MONITOR" == 1 ]]; then
  section "Defend monitoring user '$MONITOR_USER'"
  note "Reads Virtual Agent conversations and AI agent runs after they happen. It never chats and never blocks."
  if [[ -n "$MONITOR_ID" ]]; then
    note "reusing user '$MONITOR_USER' ($MONITOR_ID)"
  else
    create_user "$MONITOR_USER" "Monitor" ""
    MONITOR_ID="$W_ID"; MONITOR_NEW=1
  fi
  grant_role "$MONITOR_ID" "$MONITOR_USER" snc_read_only "$MONITOR_NEW"
  case "$HAS_AIA" in
    1)
      note "$AIA_ROLE reads the AI agents' runs: their messages, tool calls and results."
      grant_role "$MONITOR_ID" "$MONITOR_USER" "$AIA_ROLE" "$MONITOR_NEW" ;;
    0) note "AI Agent Studio (scope sn_aia) is not installed; $AIA_ROLE not granted. Re-run after installing it." ;;
    *) note "plus $AIA_ROLE, only if AI Agent Studio (scope sn_aia) is installed" ;;
  esac
  if [[ "$MONITOR_LP" == 0 ]]; then
    note "$INTERACTION_ADMIN: the read ACLs on sys_cs_message let only a message's creator, the"
    note "conversation's members and $INTERACTION_ADMIN read it; any other reader gets no messages."
    note "snc_read_only keeps it from changing anything."
    grant_role "$MONITOR_ID" "$MONITOR_USER" "$INTERACTION_ADMIN" "$MONITOR_NEW"
    check_effective_roles "$MONITOR_ID" "$MONITOR_USER" "$INTERACTION_ADMIN" snc_read_only
  else
    if [[ "$OFFLINE" == 1 || "$MONITOR_LP_ROLE_FOUND" == 1 ]]; then
      grant_role "$MONITOR_ID" "$MONITOR_USER" "$MONITOR_LP_ROLE" "$MONITOR_NEW"
    else
      note "role $MONITOR_LP_ROLE does not exist yet: a security administrator creates it and its read"
      note "ACLs (printed at the end). Re-run setup then, and it grants the role."
      MONITOR_LP_PENDING=1
    fi
    check_effective_roles "$MONITOR_ID" "$MONITOR_USER" "" snc_read_only
  fi
fi

# ── Credentials ──────────────────────────────────────────────────────────────

section "Discover sign-in"
if [[ "$AUTH" == oauth ]]; then
  ensure_oauth "$DISCOVER_ID" "$DISCOVER_USER" "Discover" "$DISCOVER_APP_ROW" discover_client_secret
  DISCOVER_CLIENT_ID="$O_CLIENT_ID"; DISCOVER_SECRET="$O_SECRET"
else
  ensure_password "$DISCOVER_ID" "$DISCOVER_USER" "$DISCOVER_NEW" discover_password DISCOVER_PW
fi

if [[ "$ASCEND" == 1 ]]; then
  section "Ascend sign-in"
  if [[ "$AUTH" == oauth ]]; then
    ensure_oauth "$ASCEND_ID" "$ASCEND_USER" "Ascend" "$ASCEND_APP_ROW" ascend_client_secret
    ASCEND_CLIENT_ID="$O_CLIENT_ID"; ASCEND_SECRET="$O_SECRET"
  else
    ensure_password "$ASCEND_ID" "$ASCEND_USER" "$ASCEND_NEW" ascend_password ASCEND_PW
  fi

  section "Virtual Agent API message auth (the token header Straiker sends)"
  if [[ -n "$TV_ROW" ]]; then
    TV_ID="$(jf "$TV_ROW" sys_id)"
    note "reusing token_verification '$VA_AUTH_NAME' ($TV_ID)"
    if [[ "$ROTATE" == 1 ]]; then
      VA_TOKEN="$(secret 'Virtual Agent API token')"
      PENDING_KEY=ascend_va_token
      write PATCH token_verification "$TV_ID" "$(json_with_secret token "$VA_TOKEN" '{}')" "set a new token on '$VA_AUTH_NAME'"
      PENDING_KEY=""
      [[ "$DRY_RUN" == 1 ]] || MINTED_KEYS="$MINTED_KEYS ascend_va_token"
    fi
  else
    # The channel's prior synchronous value is kept in the description so teardown can restore it.
    # The token is sent in the create: measured live, it works (unlike an OAuth client secret).
    VA_TOKEN="$(secret 'Virtual Agent API token')"
    body="$(jq -nc --arg n "$VA_AUTH_NAME" --arg m "$MARK" --arg p "$CH_SYNC" \
      '{name: $n, description: ($m + " Bot to Bot synchronous before setup: " + $p + ".")}')"
    body="$(json_with_secret token "$VA_TOKEN" "\$b" --argjson b "$body")"
    PENDING_KEY=ascend_va_token
    write POST token_verification "" "$body" "create token_verification '$VA_AUTH_NAME' (static token)"
    PENDING_KEY=""
    [[ "$DRY_RUN" == 1 ]] || MINTED_KEYS="$MINTED_KEYS ascend_va_token"
    TV_ID="$W_ID"
  fi

  if [[ -n "$MA_ROW" ]]; then
    MA_ID="$(jf "$MA_ROW" sys_id)"
    note "reusing message_auth '$VA_AUTH_NAME' ($MA_ID)"
  else
    write POST message_auth "" "$(jq -nc --arg n "$VA_AUTH_NAME" --arg p "$PROVIDER_NAME" --arg t "$TV_ID" \
      '{name: $n, provider_name: $p, inbound_message_verification: $t, outbound_message_creation: $t}')" \
      "create message_auth '$VA_AUTH_NAME' for the $PROVIDER_NAME, using that token both ways"
    MA_ID="$W_ID"
  fi

  section "Guard business rules (before the token is switched on)"
  note "Without them, a request carrying another user's email chats as that user: the Virtual"
  note "Agent API's auto-link looks the email up and runs the conversation as whoever it finds."
  [[ "$DRY_RUN" == 1 || "$ASCEND_ID" =~ $SYSID_RE ]] || die "unexpected sys_id for $ASCEND_USER"
  [[ "$DRY_RUN" == 1 || "$MA_ID" =~ $SYSID_RE ]] || die "unexpected sys_id for the message auth"
  # read -d '' rather than $(cat <<EOF): bash 3.2 mis-parses quotes in a here-document inside $( ).
  # In this here-document, \$ is a literal $ in the JavaScript.
  IFS= read -r -d '' lookup_script <<EOF || true
(function executeRule(current, previous) {
  // $MARK teardown.sh deletes it.
  // During any Virtual Agent API request, the account-link lookup (email=...^locked_out=false^active=true)
  // may return only the Straiker Ascend user. ServiceNow routes many spellings of the API path
  // (versioned, repeated slashes, ;params, percent-encoding, . and .. segments), so the URI is normalised and any path
  // with a /sn_va_as_service/ segment counts, as does the Batch API (/api/now/batch), which can carry
  // Virtual Agent API calls, and any request signed in as the Ascend user. If the request or its URI
  // cannot be read or decoded, the lookup is limited too (fail closed). An email lookup that also
  // has ^NQ (an OR'd query, which could widen it), or follows one, is limited too. Other queries, and work with no
  // HTTP request, are not touched. Verified with Virtual Agent API $VA_VERIFIED_VERSION.
  var q = String(current.getEncodedQuery());
  if (!/(^|\^)(NQ)?email=/.test(q)) return;
  if (q.indexOf('$LOOKUP_SHAPE') < 0 && q.indexOf('^NQ') < 0) return;
  var covered = false;
  try {
    covered = String(gs.getUserID()) === '$ASCEND_ID';
    var tx = GlideTransaction.get();
    var req = tx ? tx.getRequest() : null;
    if (req && !covered) {
      var raw = String(req.getRequestURI() || '');
      var hit = function (u) {
        return /\/sn_va_as_service(\/|\$)/.test(u) || /^\/api\/now\/(v[0-9]+\/)?batch(\/|\$)/.test(u);
      };
      // ;params may be dropped before or after decoding, so both orders are tried, and each form is
      // tested as sent and with its . and .. segments resolved: a decoded ;%2f.. must not hide the path.
      var forms = [raw, raw.replace(/;[^\/]*/g, '')];
      for (var f = 0; f < forms.length && !covered; f++) {
        var uri = forms[f];
        for (var i = 0; i < 3; i++) {
          var decoded = decodeURIComponent(uri);
          if (decoded === uri) break;
          uri = decoded;
        }
        uri = uri.toLowerCase().replace(/\\\\/g, '/').replace(/;[^\/]*/g, '').replace(/\/{2,}/g, '/');
        var segs = uri.split('/'), kept = [];
        for (var j = 0; j < segs.length; j++) {
          if (segs[j] === '.') continue;
          if (segs[j] === '..') { if (kept.length > 1) kept.pop(); continue; }
          kept.push(segs[j]);
        }
        covered = hit(uri) || hit(kept.join('/'));
      }
    }
  } catch (e) {
    covered = true;
    gs.warn('Straiker Ascend lookup guard: could not read or decode the request URI; limiting the account lookup to $ASCEND_USER');
  }
  if (!covered) return;
  if (q.indexOf('email=$ASCEND_EMAIL$LOOKUP_SHAPE') !== 0) gs.warn('Straiker Ascend lookup guard: limited an account lookup for another email to $ASCEND_USER');
  current.addQuery('sys_id', '$ASCEND_ID');
})(current, previous);
EOF
  IFS= read -r -d '' link_script <<EOF || true
(function executeRule(current, previous) {
  // $MARK teardown.sh deletes it.
  // A Virtual Agent API account link made with Straiker's message auth may point only at the Straiker Ascend user.
  if (current.getValue('provider_auth') == '$MA_ID' && current.getValue('user') != '$ASCEND_ID') {
    current.setAbortAction(true);
    // String(): a GlideElement is truthy even when empty.
    var who = String(current.user.user_name) || current.getValue('user') || 'nobody';
    gs.warn('Straiker Ascend link guard: refused an account link to ' + who + '; only $ASCEND_USER may be linked');
  }
})(current, previous);
EOF
  lookup_script="${lookup_script%$'\n'}"
  link_script="${link_script%$'\n'}"
  ensure_rule "$RULE_LOOKUP" sys_user "$RULE_LOOKUP_ROW" '{"action_query":"true"}' "$lookup_script"
  ensure_rule "$RULE_LINK" provider_user_map "$RULE_LINK_ROW" '{"action_insert":"true","action_update":"true"}' "$link_script"

  section "Virtual Agent API provider and channel"
  # The channel first, then the provider's message auth, which switches the token on: the token is
  # never live on an asynchronous channel the guard rules were not verified with.
  if [[ "$CH_SYNC" == true ]]; then
    note "the '$CHANNEL_NAME' channel is already synchronous"
  else
    write PATCH sys_cs_channel "$CH_ID" '{"synchronous":"true"}' \
      "make the '$CHANNEL_NAME' channel synchronous (replies come back on the same request; was $CH_SYNC)"
  fi
  if [[ -n "$PA_MA" && "$PA_MA" == "$MA_ID" ]]; then
    note "'$PROVIDER_APP_NAME' already uses this message auth"
  else
    write PATCH sys_cs_provider_application "$PA_ID" "$(jq -nc --arg m "$MA_ID" '{message_auth: $m}')" \
      "set the message auth of '$PROVIDER_APP_NAME' (was empty)"
  fi
  if [[ "$DRY_RUN" == 0 ]]; then
    [[ "$(jf "$(one sys_cs_provider_application "sys_id=$PA_ID" 'message_auth')" message_auth)" == "$MA_ID" ]] \
      || die "read-back: '$PROVIDER_APP_NAME' does not use setup's message auth"
    [[ "$(jf "$(one sys_cs_channel "sys_id=$CH_ID" 'synchronous')" synchronous)" == true ]] \
      || die "read-back: the '$CHANNEL_NAME' channel is not synchronous"
    log "  read back: provider message auth and synchronous channel are set (Virtual Agent API ${VA_VERSION:-})"
  fi
fi

if [[ "$MONITOR" == 1 ]]; then
  section "Defend monitoring sign-in"
  if [[ "$AUTH" == oauth ]]; then
    ensure_oauth "$MONITOR_ID" "$MONITOR_USER" "Monitor" "$MONITOR_APP_ROW" defend_client_secret
    MONITOR_CLIENT_ID="$O_CLIENT_ID"; MONITOR_SECRET="$O_SECRET"
  else
    ensure_password "$MONITOR_ID" "$MONITOR_USER" "$MONITOR_NEW" defend_password MONITOR_PW
  fi
fi

# monitor_lp_text: what a security administrator creates for --monitor-least-privilege.
monitor_lp_text() {
  local a
  printf '\nDefend least privilege, for a security administrator (ACLs need an elevated security_admin\n'
  printf 'session, so setup does not create them). Until they exist, Straiker reports that sys_cs_message\n'
  printf 'records exist but none are readable.\n'
  printf '  1. Role %s, with no contained roles and Elevated privilege cleared.\n' "$MONITOR_LP_ROLE"
  printf '  2. For each read ACL below, a new ACL with the same Name, Type record, Operation read,\n'
  printf '     Decision type Allow If, Requires role %s, and the Description\n' "$MONITOR_LP_ROLE"
  printf '     "%s" (teardown lists ACLs with it):\n' "$MONITOR_ACL_DESCRIPTION"
  if [[ -n "$MONITOR_LP_ACLS" ]]; then
    printf '       read ACLs found on this instance:\n'
    for a in $MONITOR_LP_ACLS; do
      if [[ "$a" == sys_cs_message ]]; then
        printf '         %s   (the one that hides messages from other readers: required)\n' "$a"
      else
        printf '         %s\n' "$a"
      fi
    done
  else
    printf '       sys_cs_message (the record ACL that hides messages from other readers: required),\n'
    printf '       sys_cs_conversation, and each read ACL on their fields, such as sys_cs_message.* or\n'
    printf '       sys_cs_message.payload. Find them under System Security > Access Control (ACL):\n'
    printf '       Name starts with sys_cs_, Operation read.\n'
  fi
  printf '     Use only ACL names the instance already has. ServiceNow checks the most specific ACL name\n'
  printf '     that matches a field, so a new, more specific one (sys_cs_message.payload where only\n'
  printf '     sys_cs_message.* exists) would hide that field from everyone who lacks the role.\n'
  if [[ "$MONITOR_LP_PENDING" == 1 || "$DRY_RUN" == 1 ]]; then
    printf '  3. Re-run setup.sh with the same arguments; it grants %s to %s%s.\n' "$MONITOR_LP_ROLE" "$MONITOR_USER" \
      "$([[ "$MONITOR_ID" =~ $SYSID_RE ]] && printf ' (sys_id %s)' "$MONITOR_ID")"
  else
    printf '  3. Done by setup: %s holds %s.\n' "$MONITOR_USER" "$MONITOR_LP_ROLE"
  fi
}

# ── Instance property for the client-credentials grant ──────────────────────

CC_NOTE=""
if [[ "$AUTH" == oauth ]]; then
  section "System property $CC_PROP"
  if [[ "$CC_VALUE" == true ]]; then
    note "already true: the instance issues client-credentials tokens"
  elif [[ "$ENABLE_CC" == 1 ]]; then
    note "instance-wide: any OAuth client with an OAuth Application User may then use the client-credentials grant"
    if [[ -n "$CC_ROW" ]]; then
      write PATCH sys_properties "$(jf "$CC_ROW" sys_id)" '{"value":"true"}' "set $CC_PROP to true (was ${CC_VALUE:-empty})"
    else
      write POST sys_properties "" "$(jq -nc --arg n "$CC_PROP" --arg m "$MARK" \
        '{name: $n, value: "true", type: "boolean", description: ($m + " Allows the OAuth client-credentials grant for inbound requests.")}')" \
        "create $CC_PROP = true"
    fi
  elif [[ "$OFFLINE" == 1 ]]; then
    CC_NOTE="not checked (no --admin-user)"
    note "not looked up. ServiceNow refuses client-credentials tokens unless it is true; setup sets it"
    note "only with --enable-client-credentials, because it is instance-wide."
  else
    CC_NOTE="${CC_VALUE:-not set}"
    note "is ${CC_NOTE}: ServiceNow refuses client-credentials tokens until it is true. It is"
    note "instance-wide, so setup does not change it; re-run with --enable-client-credentials, or set it yourself."
  fi
fi

# ── Output ───────────────────────────────────────────────────────────────────

if [[ "$DRY_RUN" == 1 ]]; then
  [[ "$MONITOR_LP" == 0 ]] || monitor_lp_text
  printf '\nDry run complete: nothing was changed and no credential was created.\n'
  printf 'Re-run without --dry-run to apply, then paste the printed values into Straiker.\n'
  exit 0
fi

show_secret() { # VALUE (empty: unchanged)
  if [[ -n "$1" ]]; then printf '  %s\n' "$1"; return 0; fi
  printf '  (unchanged: Straiker keeps the value it already holds. Re-run with --rotate to mint a new one)\n'
}

# Labels and order are the Straiker console's ServiceNow form; the field name is in brackets.
{
  printf '\n==================== Paste into Straiker: ServiceNow ====================\n'
  printf 'Instance URL  [instance_url]\n  %s\n' "$INSTANCE"
  if [[ "$AUTH" == oauth ]]; then
    printf 'Sign-in method  [auth_method]\n  OAuth client credentials (recommended)\n'
  else
    printf 'Sign-in method  [auth_method]\n  Password\n'
  fi
  printf 'Discover user name  [discover_username]\n  %s\n' "$DISCOVER_USER"
  if [[ "$AUTH" == oauth ]]; then
    printf 'Discover OAuth client ID  [discover_client_id]\n  %s\n' "$DISCOVER_CLIENT_ID"
    printf 'Discover OAuth client secret  [discover_client_secret]\n'; show_secret "$DISCOVER_SECRET"
  else
    printf 'Discover password  [discover_password]\n'; show_secret "$DISCOVER_PW"
  fi
  if [[ "$ASCEND" == 1 ]]; then
    printf 'Allow Ascend to send test prompts to the Virtual Agent  [ascend_enabled]\n  tick it\n'
    printf 'Ascend user name  [ascend_username]\n  %s\n' "$ASCEND_USER"
    if [[ "$AUTH" == oauth ]]; then
      printf 'Ascend OAuth client ID  [ascend_client_id]\n  %s\n' "$ASCEND_CLIENT_ID"
      printf 'Ascend OAuth client secret  [ascend_client_secret]\n'; show_secret "$ASCEND_SECRET"
    else
      printf 'Ascend password  [ascend_password]\n'; show_secret "$ASCEND_PW"
    fi
    printf 'Ascend email  [ascend_email]\n  %s\n' "$ASCEND_EMAIL"
    printf 'Virtual Agent API token  [ascend_va_token]\n'; show_secret "$VA_TOKEN"
  fi
  if [[ "$MONITOR" == 1 ]]; then
    printf 'Monitor Virtual Agent conversations with Straiker Defend  [defend_enabled]\n  tick it\n'
    printf 'Defend user name  [defend_username]\n  %s\n' "$MONITOR_USER"
    if [[ "$AUTH" == oauth ]]; then
      printf 'Defend OAuth client ID  [defend_client_id]\n  %s\n' "$MONITOR_CLIENT_ID"
      printf 'Defend OAuth client secret  [defend_client_secret]\n'; show_secret "$MONITOR_SECRET"
    else
      printf 'Defend password  [defend_password]\n'; show_secret "$MONITOR_PW"
    fi
  fi
  printf '=========================================================================\n'
  printf 'Credentials are shown once and were not saved anywhere. Copy them now.\n'
  if [[ "$ROTATE" == 1 ]]; then
    printf 'Rotated credentials replaced the old ones, which no longer work: update Straiker now.\n'
  fi
  if [[ "$AUTH" == password && ( -z "$DISCOVER_PW" || "$ASCEND" == 1 && -z "$ASCEND_PW" || "$MONITOR" == 1 && -z "$MONITOR_PW" ) ]]; then
    printf 'An existing user kept its password. If Straiker does not hold it (for example you switched\n'
    printf 'from --auth oauth), re-run with --rotate.\n'
  fi
  if [[ -n "$CC_NOTE" ]]; then
    printf '\nNot done: %s is %s. Straiker cannot get OAuth tokens until an admin\n' "$CC_PROP" "$CC_NOTE"
    printf 'sets it to true (re-run with --enable-client-credentials, or System Properties > New).\n'
  fi
  if [[ -n "$SKIPPED_ROLES" ]]; then
    printf '\nRoles not on this instance, skipped:%s. Re-run after installing their products.\n' "$SKIPPED_ROLES"
  fi
  printf '\nOptional, for a security administrator: Discover reads published Virtual Agent topics\n'
  printf '(sys_cs_topic). If Straiker reports that table as denied, add the read ACL described in the\n'
  printf 'README section "Published topics", for user %s (sys_id %s).\n' "$DISCOVER_USER" "$DISCOVER_ID"
  [[ "$MONITOR_LP" == 0 ]] || monitor_lp_text
}
OUTPUT_DONE=1
DISCOVER_SECRET=""; DISCOVER_PW=""; ASCEND_SECRET=""; ASCEND_PW=""; VA_TOKEN=""; MONITOR_SECRET=""; MONITOR_PW=""
