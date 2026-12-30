#!/usr/bin/env bash
# Straiker: remove what setup.sh created on a ServiceNow instance.
#
# Finds the Straiker users (Discover, Ascend, Defend monitoring), their OAuth applications, and
# (with Ascend) the Virtual Agent API message auth, token and guard business rules setup made,
# lists them, and after you confirm deletes them and restores the Virtual Agent API settings setup
# changed. Records setup did not create (no setup marker, or not shaped the way setup makes them)
# are never touched.
#
# Run live on a Brazil developer instance (December 2026). See "Verified live" in the README.
#
# Docs: https://github.com/straiker-ai/straiker-integrations/tree/main/platforms/servicenow
set -euo pipefail

# Read the admin password and drop it from the environment before any child process starts.
ADMIN_PW_ENV="${SERVICENOW_ADMIN_PASSWORD:-}"
unset SERVICENOW_ADMIN_PASSWORD

readonly HOST_RE='^https://[a-z0-9]([a-z0-9-]*[a-z0-9])?(\.[a-z0-9]([a-z0-9-]*[a-z0-9])?)*\.(service-now\.com|servicenowservices\.com)$'
readonly NAME_RE='^[A-Za-z0-9][A-Za-z0-9._-]{0,39}$'
readonly ADMIN_RE='^[A-Za-z0-9][A-Za-z0-9._@+-]{0,99}$'
readonly SYSID_RE='^[0-9a-f]{32}$'
readonly MARK='Created by Straiker setup.sh (straiker-integrations, platforms/servicenow).'
readonly DISCOVER_ROLES='snc_read_only one_extend_viewer sn_nowassist_admin.user sn_aia.viewer'
readonly MONITOR_ROLES='snc_read_only interaction_admin straiker_monitor_reader sn_aia.viewer'
readonly MONITOR_LP_ROLE='straiker_monitor_reader'
readonly MONITOR_ACL_DESCRIPTION='Straiker Defend: Virtual Agent conversations'
readonly CC_PROP='glide.oauth.inbound.client.credential.grant_type.enabled'
readonly CHANNEL_NAME='Bot to Bot'
readonly PROVIDER_APP_NAME='VA Bot to Bot Provider Application'
readonly VA_AUTH_NAME='Straiker Ascend VA API'
readonly RULE_LOOKUP='Straiker Ascend: VA API user lookup'
readonly RULE_LINK='Straiker Ascend: VA API account links'
readonly TOPIC_ACL_DESCRIPTION='Straiker Discover: published Virtual Agent topics'

usage() {
  cat <<'EOF'
Usage: teardown.sh --instance URL --admin-user NAME [--discover-user NAME] [--ascend-user NAME]
                   [--monitor-user NAME] [--disable-client-credentials] [--yes] [--dry-run] [--help]

Removes what setup.sh created on one ServiceNow instance. Run it as a user with the admin role.
The admin password is read from SERVICENOW_ADMIN_PASSWORD, or asked for on the terminal.

  --instance URL                https://<instance>.service-now.com. Required.
  --admin-user NAME             Admin user (default: $SERVICENOW_ADMIN_USER). Required.
  --discover-user NAME          Discover user name (default: straiker_discover).
  --ascend-user NAME            Ascend user name (default: straiker_ascend).
  --monitor-user NAME           Defend monitoring user name (default: straiker_monitor).
  --disable-client-credentials  Also set glide.oauth.inbound.client.credential.grant_type.enabled
                                back to false. It is instance-wide, so by default it is kept:
                                other OAuth clients may rely on it.
  --yes                         Do not ask for confirmation.
  --dry-run                     Print what would be removed; change nothing.
  -h, --help                    Show this help.
  --auth, --ascend, --ascend-email, --monitor, --monitor-least-privilege, --rotate,
  --enable-client-credentials and --allow-unverified-va-version are accepted, so setup.sh's
  arguments can be reused, and ignored.

Straiker stops working for this connection at once. Remove the integration in the Straiker
console too. Virtual Agent conversations and interactions Ascend made are kept, and so is every
conversation the Defend monitor read.
EOF
}

log() { printf '%s\n' "$*" >&2; }
trap 'exit 1' TERM
die() { log "error: $*"; kill -TERM "$$" 2>/dev/null || true; exit 1; }

INSTANCE_ARG=""
ADMIN_USER="${SERVICENOW_ADMIN_USER:-}"
DISCOVER_USER="straiker_discover"
ASCEND_USER="straiker_ascend"
MONITOR_USER="straiker_monitor"
DISABLE_CC=0
YES=0
DRY_RUN=0

need_value() { [[ $# -ge 2 && -n "$2" ]] || die "$1 needs a value (try --help)"; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --instance) need_value "$@"; INSTANCE_ARG="$2"; shift 2 ;;
    --instance=*) INSTANCE_ARG="${1#*=}"; shift ;;
    --admin-user) need_value "$@"; ADMIN_USER="$2"; shift 2 ;;
    --admin-user=*) ADMIN_USER="${1#*=}"; shift ;;
    --discover-user) need_value "$@"; DISCOVER_USER="$2"; shift 2 ;;
    --discover-user=*) DISCOVER_USER="${1#*=}"; shift ;;
    --ascend-user) need_value "$@"; ASCEND_USER="$2"; shift 2 ;;
    --ascend-user=*) ASCEND_USER="${1#*=}"; shift ;;
    --monitor-user) need_value "$@"; MONITOR_USER="$2"; shift 2 ;;
    --monitor-user=*) MONITOR_USER="${1#*=}"; shift ;;
    --disable-client-credentials) DISABLE_CC=1; shift ;;
    --auth|--ascend-email) need_value "$@"; shift 2 ;;
    --auth=*|--ascend-email=*|--ascend|--monitor|--monitor-least-privilege|--rotate|--enable-client-credentials|--allow-unverified-va-version) shift ;;
    --yes|-y) YES=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --admin-password*|--password*) die "the admin password is never an argument; set SERVICENOW_ADMIN_PASSWORD or type it when asked" ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown argument: $1 (try --help)" ;;
  esac
done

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
[[ "$INSTANCE" =~ $HOST_RE ]] || die "not a ServiceNow instance URL: $INSTANCE_ARG"
for n in "$DISCOVER_USER" "$ASCEND_USER" "$MONITOR_USER"; do
  [[ "$n" =~ $NAME_RE ]] || die "invalid user name: $n"
  case "$(lower "$n")" in admin|administrator) die "refusing to remove '$n'" ;; esac
done
[[ -n "$ADMIN_USER" ]] || die "--admin-user is required (or set SERVICENOW_ADMIN_USER)"
[[ "$ADMIN_USER" =~ $ADMIN_RE ]] || die "invalid --admin-user: $ADMIN_USER"
case " $(lower "$DISCOVER_USER") $(lower "$ASCEND_USER") $(lower "$MONITOR_USER") " in
  *" $(lower "$ADMIN_USER") "*) die "--admin-user must not be one of the Straiker accounts" ;;
esac

command -v curl >/dev/null 2>&1 || die "curl is required"
command -v jq >/dev/null 2>&1 || die "jq is required (https://jqlang.org/download/)"

admin_pw="$ADMIN_PW_ENV"
ADMIN_PW_ENV=""
if [[ -z "$admin_pw" ]]; then
  [[ -r /dev/tty ]] || die "set SERVICENOW_ADMIN_PASSWORD; there is no terminal to ask for the password on"
  printf 'Password for %s on %s: ' "$ADMIN_USER" "$INSTANCE" >/dev/tty
  IFS= read -rs admin_pw </dev/tty || admin_pw=""
  printf '\n' >/dev/tty
fi
[[ -n "$admin_pw" ]] || die "no admin password given"
ADMIN_B64="$(printf '%s:%s' "$ADMIN_USER" "$admin_pw" | base64 | tr -d '\n')"
admin_pw=""

# ── REST helpers (as in setup.sh) ────────────────────────────────────────────

API_CODE=""
API_BODY=""
api() {
  local method="$1" path="$2" body="$3" raw
  shift 3
  local -a data=()
  [[ -z "$body" ]] || data=(-H 'Content-Type: application/json' --data-binary @-)
  if ! raw="$(curl -sS --proto '=https' --max-redirs 0 --connect-timeout 15 --max-time 120 \
      -K <(printf 'header = "Authorization: Basic %s"\n' "$ADMIN_B64") \
      -H 'Accept: application/json' -X "$method" -w '\n%{http_code}' \
      ${data[@]+"${data[@]}"} "$@" "$INSTANCE$path" < <(printf '%s' "$body"))"; then
    API_CODE="000"; API_BODY="could not reach $INSTANCE"
    return 0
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

rows() {
  api GET "/api/now/table/$1" "" -G \
    --data-urlencode "sysparm_query=$2" --data-urlencode "sysparm_fields=$3" \
    --data-urlencode "sysparm_limit=${4:-2}" --data-urlencode 'sysparm_exclude_reference_link=true'
  case "$API_CODE" in
    2??) ;;
    401) die "$INSTANCE refused the admin user name or password" ;;
    403) die "access denied reading $1. Run as a user with the admin role. ServiceNow said: $(err_msg)" ;;
    *) die "reading $1 failed: HTTP $API_CODE $(err_msg)" ;;
  esac
  printf '%s' "$API_BODY" | jq -ce '.result | arrays' 2>/dev/null \
    || die "unexpected response reading $1 (developer instances hibernate: wake it in the developer portal)"
}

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

# all_ids TABLE QUERY: the sys_id of every matching record, page by page (1000 at a time).
all_ids() {
  local off=0 n
  while :; do
    api GET "/api/now/table/$1" "" -G \
      --data-urlencode "sysparm_query=$2^ORDERBYsys_id" --data-urlencode 'sysparm_fields=sys_id' \
      --data-urlencode 'sysparm_limit=1000' --data-urlencode "sysparm_offset=$off"
    [[ "$API_CODE" == 2?? ]] || die "reading $1 failed: HTTP $API_CODE $(err_msg)"
    printf '%s' "$API_BODY" | jq -r '.result[]?.sys_id // empty' || exit 1
    n="$(printf '%s' "$API_BODY" | jq '.result | length')" || exit 1
    [[ "$n" -ge 1000 ]] || break
    off=$((off + 1000))
  done
}

# try_rows TABLE QUERY FIELDS LIMIT: like rows, but best effort: on any error it prints [] and
# records the table in UNREAD, so a lookup that only feeds advice cannot stop teardown.
UNREAD=""
try_rows() {
  api GET "/api/now/table/$1" "" -G \
    --data-urlencode "sysparm_query=$2" --data-urlencode "sysparm_fields=$3" \
    --data-urlencode "sysparm_limit=$4" --data-urlencode 'sysparm_exclude_reference_link=true'
  if [[ "$API_CODE" == 2?? ]] && printf '%s' "$API_BODY" | jq -ce '.result | arrays' 2>/dev/null; then return 0; fi
  printf '[]'
  return 1
}

jf() { printf '%s' "$1" | jq -r --arg k "$2" '.[$k] // empty'; }
has_word() { case " $1 " in *" $2 "*) return 0 ;; *) return 1 ;; esac; }

# The plan: parallel arrays, run in order after confirmation.
P_METHOD=()
P_TABLE=()
P_ID=()
P_BODY=()
P_WHAT=()
KEPT=()
plan() { # METHOD TABLE SYS_ID BODY WHAT
  [[ "$3" =~ $SYSID_RE ]] || die "unexpected sys_id '$3' for: $5"
  P_METHOD+=("$1"); P_TABLE+=("$2"); P_ID+=("$3"); P_BODY+=("$4"); P_WHAT+=("$5")
}
keep() { KEPT+=("$1"); }

# ── Find what setup created (read-only) ──────────────────────────────────────

admin_row="$(one sys_user "user_name=$ADMIN_USER" 'sys_id')"
[[ -n "$admin_row" ]] || die "no user named $ADMIN_USER on $INSTANCE"
admin_roles="$(rows sys_user_has_role "user=$(jf "$admin_row" sys_id)^role.name=admin" sys_id 1)"
[[ "$admin_roles" != "[]" ]] || die "$ADMIN_USER does not have the admin role"

# Virtual Agent API, in this order: clear the provider's message auth and delete the message auth (the
# token stops working), restore the channel, delete the token, and only then the guard rules. The
# token record holds the channel's setting from before setup, so it is deleted only after the channel
# is restored: a re-run after a failed restore still finds that setting.
TV_ROW="$(one token_verification "name=$VA_AUTH_NAME" 'sys_id,description')"
KEEP_RULES=""
if [[ -n "$TV_ROW" && "$(jf "$TV_ROW" description)" != *"$MARK"* ]]; then
  keep "token_verification '$VA_AUTH_NAME': setup did not create it"
  KEEP_RULES="a token named '$VA_AUTH_NAME' is kept"
  TV_ROW=""
fi
TV_ID="$(jf "$TV_ROW" sys_id)"
MA_ROW="$(one message_auth "name=$VA_AUTH_NAME" 'sys_id,inbound_message_verification')"
if [[ -n "$MA_ROW" && ( -z "$TV_ID" || "$(jf "$MA_ROW" inbound_message_verification)" != "$TV_ID" ) ]]; then
  keep "message_auth '$VA_AUTH_NAME': it does not use setup's token"
  KEEP_RULES="a message auth named '$VA_AUTH_NAME' is kept"
  MA_ROW=""
fi
MA_ID="$(jf "$MA_ROW" sys_id)"

pa_row="$(one sys_cs_provider_application "name=$PROVIDER_APP_NAME^inbound_id=ServiceNow" 'sys_id,message_auth,message_auth.name')"
PA_MA="$(jf "$pa_row" message_auth)"
if [[ -n "$PA_MA" && -n "$MA_ID" && "$PA_MA" == "$MA_ID" ]]; then
  plan PATCH sys_cs_provider_application "$(jf "$pa_row" sys_id)" '{"message_auth":""}' "clear the message auth of '$PROVIDER_APP_NAME' (empty before setup)"
elif [[ -n "$PA_MA" && "$(jf "$pa_row" message_auth.name)" == "$VA_AUTH_NAME" ]]; then
  KEEP_RULES="'$PROVIDER_APP_NAME' still uses a message auth named '$VA_AUTH_NAME' that teardown does not remove"
fi
[[ -z "$MA_ID" ]] || plan DELETE message_auth "$MA_ID" "" "delete message_auth '$VA_AUTH_NAME'"

CH_ID="$(jf "$(one sys_cs_channel "name=$CHANNEL_NAME" 'sys_id')" sys_id)"
if [[ -n "$TV_ROW" ]]; then
  prior="$(jf "$TV_ROW" description | sed -n 's/.*Bot to Bot synchronous before setup: \([a-z]*\)\..*/\1/p')"
  ch_row="$(one sys_cs_channel "name=$CHANNEL_NAME" 'sys_id,synchronous')"
  if [[ -n "$ch_row" && "$(jf "$ch_row" synchronous)" == true ]]; then
    if [[ "$prior" == false ]]; then
      plan PATCH sys_cs_channel "$(jf "$ch_row" sys_id)" '{"synchronous":"false"}' "make the '$CHANNEL_NAME' channel asynchronous again, as before setup"
    else
      keep "'$CHANNEL_NAME' channel synchronous: it already was before setup (${prior:-not recorded})"
    fi
  fi
fi
[[ -z "$TV_ID" ]] || plan DELETE token_verification "$TV_ID" "" "delete token_verification '$VA_AUTH_NAME' (the Virtual Agent API token)"

for r in "$RULE_LOOKUP|sys_user" "$RULE_LINK|provider_user_map"; do
  rrow="$(one sys_script "name=${r%%|*}^collection=${r#*|}" 'sys_id,description')"
  [[ -n "$rrow" ]] || continue
  if [[ "$(jf "$rrow" description)" != *"$MARK"* ]]; then
    keep "business rule '${r%%|*}': setup did not create it"
  elif [[ -n "$KEEP_RULES" ]]; then
    keep "business rule '${r%%|*}': $KEEP_RULES, and the rule guards it. Remove that first, then re-run teardown"
  else
    plan DELETE sys_script "$(jf "$rrow" sys_id)" "" "delete business rule '${r%%|*}' on ${r#*|}"
  fi
done

# A user is setup's when it is web-service-only, named Straiker <label>, and holds no direct
# role beyond those setup grants. Deleting it also removes its role grants. Its OAuth application
# is setup's when it carries the marker and belongs to the user or, when the user was deleted by
# hand, when the user it names no longer exists (setup would refuse to run while it is there).
user_plan() { # NAME LABEL ALLOWED_ROLES
  local name="$1" label="$2" allowed="$3 snc_internal" row uid r m extra="" app arow au owned=0 gone=
  row="$(one sys_user "user_name=$name" 'sys_id,web_service_access_only,first_name,last_name')"
  USER_ID=""
  uid="$(jf "$row" sys_id)"
  app="Straiker $label ($name)"
  arow="$(one oauth_entity "name=$app" 'sys_id,user,comments')"
  if [[ -n "$arow" ]]; then
    au="$(jf "$arow" user)"
    if [[ "$(jf "$arow" comments)" == *"$MARK"* ]]; then
      if [[ -n "$uid" ]]; then
        if [[ "$au" == "$uid" ]]; then owned=1; fi
      elif [[ -z "$au" ]]; then
        owned=1
      elif [[ "$au" =~ $SYSID_RE && -z "$(one sys_user "sys_id=$au" 'sys_id')" ]]; then
        owned=1
      fi
    fi
    if [[ "$owned" == 1 ]]; then
      gone=""
      [[ -n "$uid" ]] || gone="; its user no longer exists"
      # Auth scopes someone added to the application by hand go first, so none is left dangling.
      for m in $(rows oauth_entity_auth_scope_mapping "oauth_entity=$(jf "$arow" sys_id)" sys_id 100 | jq -r '.[].sys_id'); do
        plan DELETE oauth_entity_auth_scope_mapping "$m" "" "delete auth scope mapping $m of OAuth application '$app'"
      done
      plan DELETE oauth_entity "$(jf "$arow" sys_id)" "" "delete OAuth application '$app' (its client ID and secret stop working)$gone"
    else
      keep "OAuth application '$app': setup did not create it, or it belongs to another user"
    fi
  fi
  [[ -n "$row" ]] || return 0
  if [[ "$(jf "$row" web_service_access_only)" != true || "$(jf "$row" first_name)" != Straiker || "$(jf "$row" last_name)" != "$label" ]]; then
    keep "user '$name': not the web-service-only 'Straiker $label' user setup creates"
    return 0
  fi
  for r in $(rows sys_user_has_role "user=$uid^inherited=false" 'role.name' 500 | jq -r '.[]["role.name"] // empty' | sort -u); do
    has_word "$allowed" "$r" || extra="$extra $r"
  done
  if [[ -n "$extra" ]]; then
    keep "user '$name': it holds roles setup does not grant:$extra"
    return 0
  fi
  USER_ID="$uid"
}

USER_ID=""
user_plan "$ASCEND_USER" "Ascend" ""
if [[ -n "$USER_ID" ]]; then
  # Links the Virtual Agent made for the user; conversations and interactions are kept.
  for id in $(all_ids provider_user_map "user=$USER_ID"); do
    plan DELETE provider_user_map "$id" "" "delete Virtual Agent account link $id of $ASCEND_USER"
  done
  # Every channel user Ascend used is <ascend>-<something> (per session, -verify, -preflight).
  # On the Bot to Bot channel only (or, without it, those linked to the user).
  if [[ -n "$CH_ID" ]]; then
    profile_query="channel=$CH_ID^user_document=$USER_ID^ORchannel_user_idSTARTSWITH$ASCEND_USER-"
  else
    profile_query="user_document=$USER_ID"
  fi
  for id in $(all_ids sys_cs_channel_user_profile "$profile_query"); do
    plan DELETE sys_cs_channel_user_profile "$id" "" "delete Virtual Agent channel profile $id of $ASCEND_USER"
  done
  plan DELETE sys_user "$USER_ID" "" "delete user $ASCEND_USER"
fi

user_plan "$MONITOR_USER" "Monitor" "$MONITOR_ROLES"
[[ -z "$USER_ID" ]] || plan DELETE sys_user "$USER_ID" "" "delete Defend monitoring user $MONITOR_USER (and its role grants)"

user_plan "$DISCOVER_USER" "Discover" "$DISCOVER_ROLES"
DISCOVER_ID="$USER_ID"
[[ -z "$DISCOVER_ID" ]] || plan DELETE sys_user "$DISCOVER_ID" "" "delete user $DISCOVER_USER (and its role grants)"

# Advice only: setup's OAuth applications and users under names teardown was not given (setup ran
# with --discover-user, --ascend-user or --monitor-user). Listed, never removed.
planned=" ${P_ID[*]-} "
named=" $(lower "$DISCOVER_USER") $(lower "$ASCEND_USER") $(lower "$MONITOR_USER") "
other_apps="$(try_rows oauth_entity "nameSTARTSWITHStraiker ^commentsLIKECreated by Straiker setup.sh" 'sys_id,name' 50)" || keep "could not look for setup's OAuth applications under other user names"
while IFS=$'\t' read -r oid oname; do
  [[ -n "$oid" ]] || continue
  has_word "$planned" "$oid" && continue
  case "$oname" in "Straiker Discover ($DISCOVER_USER)"|"Straiker Ascend ($ASCEND_USER)"|"Straiker Monitor ($MONITOR_USER)") continue ;; esac
  keep "OAuth application '$oname' ($oid): setup made it, for a user name teardown was not given. Re-run teardown with that user's --discover-user, --ascend-user or --monitor-user"
done < <(printf '%s' "$other_apps" | jq -r '.[] | [.sys_id, .name] | @tsv')
other_users="$(try_rows sys_user "first_name=Straiker^last_nameINDiscover,Ascend,Monitor^web_service_access_only=true" 'sys_id,user_name,last_name' 50)" || keep "could not look for setup's users under other user names"
while IFS=$'\t' read -r oid oname olabel; do
  [[ -n "$oid" ]] || continue
  has_word "$planned" "$oid" && continue
  has_word "$named" "$(lower "$oname")" && continue
  keep "user '$oname' (Straiker $olabel): setup's shape, under a name teardown was not given. Re-run teardown with --$(lower "$olabel")-user $oname"
done < <(printf '%s' "$other_users" | jq -r '.[] | [.sys_id, .user_name, .last_name] | @tsv')

cc_row="$(one sys_properties "name=$CC_PROP" 'sys_id,value')"
if [[ -n "$cc_row" && "$(jf "$cc_row" value)" == true ]]; then
  if [[ "$DISABLE_CC" == 1 ]]; then
    plan PATCH sys_properties "$(jf "$cc_row" sys_id)" '{"value":"false"}' "set $CC_PROP to false (instance-wide)"
  else
    keep "$CC_PROP = true: instance-wide, so kept (pass --disable-client-credentials to set it to false)"
  fi
fi

# Advice only, so best effort: a refused read (ACLs often need security_admin) does not stop teardown.
acl_rows="$(try_rows sys_security_acl "name=sys_cs_topic^description=$TOPIC_ACL_DESCRIPTION" sys_id 10)" || UNREAD="$UNREAD sys_security_acl"
ACL_IDS="$(printf '%s' "$acl_rows" | jq -r '[.[].sys_id] | join(", ")')"
mon_acl_rows="$(try_rows sys_security_acl "description=$MONITOR_ACL_DESCRIPTION" 'sys_id,name' 100)" || UNREAD="$UNREAD sys_security_acl"
MON_ACLS="$(printf '%s' "$mon_acl_rows" | jq -r '[.[] | .name + " (" + .sys_id + ")"] | join(", ")')"
role_rows="$(try_rows sys_user_role "name=$MONITOR_LP_ROLE" 'sys_id' 1)" || UNREAD="$UNREAD sys_user_role"
MON_ROLE="$(printf '%s' "$role_rows" | jq -r '.[0].sys_id // empty')"

# ── Confirm and run ──────────────────────────────────────────────────────────

if [[ ${#P_ID[@]} -eq 0 ]]; then
  printf 'Nothing to remove: setup.sh made nothing on %s that is still there.\n' "$INSTANCE"
else
  printf '%s on %s:\n' "$([[ "$DRY_RUN" == 1 ]] && printf 'DRY RUN: nothing will be changed. Would run, in order' || printf 'To remove, in order')" "$INSTANCE"
  for i in "${!P_ID[@]}"; do
    printf '  %2d. %s /api/now/table/%s/%s   # %s\n' "$((i + 1))" "${P_METHOD[$i]}" "${P_TABLE[$i]}" "${P_ID[$i]}" "${P_WHAT[$i]}"
  done
fi
if [[ ${#KEPT[@]} -gt 0 ]]; then
  printf 'Kept:\n'
  for k in "${KEPT[@]}"; do printf '  - %s\n' "$k"; done
fi
if [[ -n "$ACL_IDS" ]]; then
  printf 'By hand, as a security administrator (teardown cannot delete ACLs): the sys_cs_topic read ACL\n'
  printf '"%s" (%s).\n' "$TOPIC_ACL_DESCRIPTION" "$ACL_IDS"
fi
if [[ -n "$MON_ACLS" ]]; then
  printf 'By hand, as a security administrator: the Defend monitoring read ACLs "%s":\n' "$MONITOR_ACL_DESCRIPTION"
  printf '%s.\n' "$MON_ACLS"
fi
if [[ -n "$MON_ROLE" ]]; then
  printf 'By hand, after those ACLs: the role %s (%s), which a security administrator created.\n' "$MONITOR_LP_ROLE" "$MON_ROLE"
fi
if [[ -n "$UNREAD" ]]; then
  printf 'Could not read%s, so the list above may miss ACLs or the role %s to remove by hand:\n' "$(printf '%s' "$UNREAD" | tr ' ' '\n' | sort -u | sed '/^$/d; s/^/ /' | tr -d '\n')" "$MONITOR_LP_ROLE"
  printf 'look for the descriptions "%s" and "%s".\n' "$TOPIC_ACL_DESCRIPTION" "$MONITOR_ACL_DESCRIPTION"
fi
[[ ${#P_ID[@]} -gt 0 && "$DRY_RUN" == 0 ]] || exit 0

if [[ "$YES" != 1 ]]; then
  [[ -r /dev/tty ]] || die "no terminal to confirm on; pass --yes to proceed"
  printf '\nType "delete" to remove them: ' >/dev/tty
  read -r answer </dev/tty || answer=""
  [[ "$answer" == "delete" ]] || die "not confirmed; nothing was changed"
fi

# Steps run in order and stop at the first failure: the guard rules are deleted only after the
# provider is cleared, the message auth and token are gone (or already were) and the channel is
# restored, so a token can never be live without them.
for i in "${!P_ID[@]}"; do
  api "${P_METHOD[$i]}" "/api/now/table/${P_TABLE[$i]}/${P_ID[$i]}" "${P_BODY[$i]}"
  case "$API_CODE" in
    2??) log "  done: ${P_WHAT[$i]}" ;;
    404) log "  already gone: ${P_WHAT[$i]}" ;;
    *)
      log "  FAILED (HTTP $API_CODE $(err_msg)): ${P_WHAT[$i]}"
      log "Stopped: nothing after this step was changed. Fix the cause and re-run teardown."
      exit 1
      ;;
  esac
done

printf '\nDone. Remove the ServiceNow integration in the Straiker console as well.\n'
