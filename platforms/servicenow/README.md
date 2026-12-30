# ServiceNow

`setup.sh` connects one ServiceNow instance to Straiker. It creates (or reuses) a read-only
Discover user and, with `--ascend`, a separate Ascend user that Straiker's red-team tests chat with
your Virtual Agent as, through ServiceNow's Virtual Agent API, and with `--monitor`, a read-only
monitoring user that Straiker Defend reads Virtual Agent conversations with. Each user signs in with its own
OAuth client-credentials application (recommended) or its own password. The script prints the
values to paste into the Straiker console. `teardown.sh` removes what it created.

Both scripts call the instance's REST Table API with `curl`, as an admin you name. They send
nothing to Straiker and write nothing to disk. Credentials are generated in memory, sent to your
instance, and printed once.

## What this connects

| Product | What it does with this access |
| --- | --- |
| Discover | Inventories the instance's AI: the Virtual Agent and its published topics, Now Assist skills, the generative AI models configured, and AI Agent Studio agents where that product is installed. Reads configuration only, never conversations. User: `straiker_discover`. Always created. |
| Ascend | Sends red-team test prompts to the instance's **Virtual Agent** (classic topics, answered synchronously) through the Virtual Agent API, as a test user with no roles. User: `straiker_ascend`, created only with `--ascend`. AI Agent Studio agents and Now Assist answers are not tested yet: the Virtual Agent API serves them only asynchronously. |
| Defend | Monitors the **Virtual Agent's conversations** after they happen: every 15 minutes it reads new conversations and their messages, rebuilds each user turn with the replies, and scores it. It reports what it finds and cannot block a reply (ServiceNow has no guardrail hook for the Virtual Agent's classic topics). User: `straiker_monitor`, created only with `--monitor`. See [Defend monitoring](#defend-monitoring). |
| Defend guardrail | Checks the **AI agent and Now Assist** prompts and responses that ServiceNow AI Guardian evaluates, before they are used, so AI Guardian can **block** them. No user: ServiceNow calls Straiker. Separate script, `setup-guardrail.sh`. See [Block with AI Guardian](#block-with-ai-guardian). |

Each product has its own user and its own credential, so the Discover credential can never chat
with the Virtual Agent or read conversations, and the Defend credential can only read. The Ascend
credential holds no role beyond `snc_internal`, so it reads what any signed-in user of your
instance may read (for example, through the Table API); to keep it to the Virtual Agent API, add a
REST API Auth Scope to the Ascend OAuth application that allows only `/api/sn_va_as_service`.

## What it creates in your account

Names in angle brackets are your arguments. `<discover>` is `straiker_discover` unless you pass
`--discover-user`, `<ascend>` is `straiker_ascend` unless you pass `--ascend-user`, and `<monitor>`
is `straiker_monitor` unless you pass `--monitor-user`.

**Discover** (always)

| Item | Where | Why |
| --- | --- | --- |
| User `<discover>`: first name `Straiker`, last name `Discover`, **Web service access only**, active, no password reset. A random password only with `--auth password`, set by a separate update after the user is created (as for OAuth client secrets, below). | `sys_user` | The identity Straiker reads as. Web-service-only means it cannot sign in to the UI. |
| Role `snc_read_only` | `sys_user_has_role` | Makes the user read-only: ServiceNow refuses its inserts, updates and deletes whatever its other roles allow. ServiceNow documents a few exempt tables, such as `sys_user_preference` and `syslog`. |
| Role `one_extend_viewer` | `sys_user_has_role` | Reads the Now Assist capability definitions (`sys_one_extend_capability`). |
| Role `sn_nowassist_admin.user` | `sys_user_has_role` | Reads the Now Assist skill configuration (`sn_nowassist_skill_config`) in AI Admin Hub. |
| Role `sn_aia.viewer`, only when the AI Agent Studio scope `sn_aia` is installed | `sys_user_has_role` | Reads AI Agent Studio agents and their configuration (`sn_aia_agent`, `sn_aia_agent_config`). It inherits `sn_mcp_client.viewer`. |

Measured on a Brazil developer instance: with these three roles, the user read
`sn_nowassist_skill_config`, `sys_one_extend_capability` and `sys_generative_ai_config`, and a
same-value update of its own record was refused. A role that does not exist on the instance (its product is not installed) is skipped and listed
at the end; re-run after installing the product. On the measured instance the user also inherited
`snc_internal`, `pa_viewer`, `sn_ace.ace_user` and `snc_required_script_writer_permission` from
these roles. Setup prints the user's effective roles, and stops if any of them is `admin`,
`security_admin`, `maint`, `impersonator`, `oauth_admin` or `user_admin`.

Discover reads, with `GET` only: `sys_user` (its own record, to verify sign-in), `sys_cs_topic`
(published topics), `sn_nowassist_skill_config`, `sys_generative_ai_config`, `sn_aia_agent` and
`sn_aia_agent_config`, `v_plugin` and `sys_scope` (which products are installed). It **cannot**
change any record (snc_read_only), read Virtual Agent conversations or messages, or chat with the
Virtual Agent.

### Published topics

Whether `snc_read_only` and the roles above can read `sys_cs_topic` depends on the instance's
ACLs. If Straiker reports the table as denied, a security administrator can add this read ACL,
which lets only the Discover user read only published topics. Setup prints the user's `sys_id`.
Setup cannot add it: changing ACLs needs an elevated `security_admin` session.

| Field | Value |
| --- | --- |
| Type, Operation, Decision type | record, read, Allow If |
| Name | `sys_cs_topic`, field `-- None --` |
| Admin overrides | cleared |
| Advanced | selected |
| Description | `Straiker Discover: published Virtual Agent topics` (teardown looks for this) |
| Script | `answer = String(gs.getUserID()) === '<sys_id of <discover>>' && gs.hasRole('snc_read_only') && String(current.getValue('published')) === '1';` |

**Ascend** (only with `--ascend`)

| Item | Where | Why |
| --- | --- | --- |
| User `<ascend>`: first name `Straiker`, last name `Ascend`, email `<ascend email>`, **Web service access only**, active. A random password only with `--auth password`. No roles beyond `snc_internal`, which every user has: setup stops if it holds any other, directly or through a group or role. | `sys_user` | The user the Virtual Agent chats with. The Virtual Agent API links each conversation to a user by email, so the email must be unique on the instance; setup checks. |
| `token_verification` **Straiker Ascend VA API**, with a random static token | Message auth | The token Straiker sends in the `token` header of each Virtual Agent API request. Without it the API rejects the request (401). Its description records whether the Bot to Bot channel was synchronous before setup, so teardown can restore it. |
| `message_auth` **Straiker Ascend VA API**, provider `VA Bot to Bot Provider`, inbound and outbound verification set to that token | Message auth | Binds the token to the Virtual Agent API's Bot to Bot provider. |
| Business rule **Straiker Ascend: VA API user lookup** on `sys_user`: before query, order 100 | `sys_script` | Guard 1, see below. |
| Business rule **Straiker Ascend: VA API account links** on `provider_user_map`: before insert and update, order 100 | `sys_script` | Guard 2, see below. |
| **Bot to Bot** channel: Synchronous set to true | `sys_cs_channel` | Replies come back on the same HTTP request, which is how Ascend reads them. |
| **VA Bot to Bot Provider Application**: Message auth set to the record above (it was empty) | `sys_cs_provider_application` | Turns token checking on for the Virtual Agent API. Set last, after both guard rules exist and the channel is synchronous: this is what switches the token on. |

The two Ascend business rules are why, on first install (while the provider application has no
message auth), setup refuses an instance where another Virtual Agent API integration has message
auth, or where the Bot to Bot channel already has conversations from other users. A re-run or
`--rotate` after that skips these two checks, so a token can always be rotated: the rules limit every Virtual Agent API account link on the instance, and synchronous mode
changes how the channel answers.

**Why the guard rules matter.** The Virtual Agent API links a request to a ServiceNow user by the
email in the request. Its auto-link action looks the email up and runs the conversation **as
whichever active user it finds**. Without the rules, anyone holding the token can chat as any
user whose email they send, with that user's access: measured on a developer instance, a request
carrying a demo user's email ran the conversation as that user, and refusing the stored link
record alone did not stop it. With the rules (measured), such a request runs as `guest`, creates
no link or interaction for the other user, and logs a warning; requests with the Ascend email run
as `<ascend>`.

- **VA API user lookup** acts only on the auto-link lookup query
  (`email=…^locked_out=false^active=true`), and only during a Virtual Agent API request. It limits
  the result to the Ascend user's `sys_id`. ServiceNow routes many spellings of the API's path to
  it (measured: `/api/sn_va_as_service/v1/bot/integration`, `//api/…`, `/api;x=1/…`,
  `/api/sn_va%5Fas_service/…`), so the rule decodes the request URI, lowercases it and drops
  repeated slashes. It drops `;parameters` both before and after decoding, and tests each result
  both as sent and with `.` and `..` segments resolved, so a `..` that appears only after decoding
  cannot hide the path. Any path with a `/sn_va_as_service/` segment counts as a Virtual Agent API
  request. The Batch API (`/api/now/batch`, `/api/now/v1/batch`), which can
  carry Virtual Agent API calls inside it, counts too, as does any request signed in as
  `<ascend>`. If the request URI cannot be read or decoded, it limits the lookup anyway (fails
  closed). Its warnings start with `Straiker Ascend lookup guard:`; it logs one each time it limits
  a lookup for another email. It matches an `email=` condition anywhere in the query, and also
  limits an email lookup that contains `^NQ` (an OR'd query that could widen it). Queries of any
  other shape, and work that runs without an HTTP request (such as scheduled jobs), are not
  touched. The rule was verified with Virtual Agent API 4.4.4 on a synchronous Bot to Bot channel,
  and its description records that version. It acts on the exact lookup query the API makes, which
  another version may change, so setup refuses any other version unless you pass
  `--allow-unverified-va-version`; then run the [guard re-check](#re-check-the-guard) right after
  setup, before you enter the values in Straiker. **Re-check the guard before anyone switches the
  Bot to Bot channel to asynchronous**, and after a Virtual Agent API upgrade.
- **VA API account links** aborts any `provider_user_map` insert or update made with Straiker's
  message auth that points at a user other than `<ascend>`, and logs
  `Straiker Ascend link guard: refused an account link to <user name>; …`.

<a id="re-check-the-guard"></a>
**Re-check the guard.** The negative check under [Verified live](#verified-live), with each rule's
warnings counted: with the Virtual Agent API token, send requests that carry **another** user's
email on several spellings of the API path, then confirm that the lookup guard stopped them, not
the link guard behind it. The first pass sends the token alone, as someone who holds only the
token would; the second also signs in as `<ascend>`, which checks the account lookup itself when
the API requires authentication. `SET_USER_TIMEZONE` starts no conversation. Each request uses a
new `userId`, so an account link left by an earlier check cannot skip the lookup. Use an active
test user with no admin role, other than `<ascend>`. The admin commands ask for the password. The
warning texts are this release's: re-run this release's `setup.sh` first if the guard rules came
from an earlier one (the output says `updated guard rule`).

```bash
INSTANCE=https://<instance>.service-now.com
ADMIN='<admin>'
ASCEND='<ascend>'                   # straiker_ascend unless you passed --ascend-user
OTHER_EMAIL='<email of another active test user>'
OTHER_USER='<user name of that user>'
read -rs VA_TOKEN                   # the Virtual Agent API token setup printed
read -rs ASCEND_SECRET              # the Ascend OAuth client secret (letters and digits only)
ASCEND_TOKEN="$(printf 'grant_type=client_credentials&client_id=%s&client_secret=%s' '<ascend client id>' "$ASCEND_SECRET" |
  curl -fsS -X POST "$INSTANCE/oauth_token.do" --data-binary @- | jq -r .access_token)"

warnings() { # as the admin: the lookup guard's warnings so far, then the link guard's naming the other user
  local q1 q2
  q1="$(jq -rn '"messageSTARTSWITHStraiker Ascend lookup guard:" | @uri')"
  q2="$(jq -rn --arg u "$OTHER_USER" '"messageSTARTSWITHStraiker Ascend link guard: refused an account link to \($u);" | @uri')"
  curl -sS -u "$ADMIN" "$INSTANCE/api/now/stats/syslog?sysparm_count=true&sysparm_query=$q1" \
    "$INSTANCE/api/now/stats/syslog?sysparm_count=true&sysparm_query=$q2" |
    jq -r .result.stats.count | paste -sd ' ' - | sed 's/^/warnings (lookup guard, link guard for the other user): /'
}
check() { # $1: an extra curl header line, or empty
  local p id code
  for p in /api/sn_va_as_service/bot/integration /api/sn_va_as_service/v1/bot/integration \
           //api/sn_va_as_service/bot/integration '/api;x=1/sn_va_as_service/bot/integration' \
           /api/sn_va%5Fas_service/bot/integration /api/x/../sn_va_as_service/bot/integration; do
    id="$ASCEND-guard-$(date +%s)-$RANDOM"
    code="$(jq -nc --arg u "$id" --arg e "$OTHER_EMAIL" \
        '{requestId: $u, clientSessionId: $u, userId: $u, emailId: $e,
          timestamp: (now * 1000 | floor), action: "SET_USER_TIMEZONE", timezone: "UTC"}' |
      curl -sS --path-as-is -o /dev/null -w '%{http_code}' -X POST "$INSTANCE$p" -H 'Content-Type: application/json' \
        -K <(printf 'header = "token: %s"\n%s\n' "$VA_TOKEN" "$1") --data-binary @-)"
    printf '%s %s\n' "$code" "$p"
  done
}
warnings
check ""                                                   # the token alone
warnings
check "header = \"Authorization: Bearer $ASCEND_TOKEN\""   # signed in as <ascend>
warnings
# With --auth password: check "header = \"Authorization: Basic <base64 of <ascend>:password>\""

# As the admin: no account link may point at the other user.
curl -sS -u "$ADMIN" -G "$INSTANCE/api/now/table/provider_user_map" \
  --data-urlencode "sysparm_query=user.email=$OTHER_EMAIL" --data-urlencode 'sysparm_fields=sys_id,sys_created_on' | jq .result
unset VA_TOKEN ASCEND_SECRET ASCEND_TOKEN
```

Whatever status each request returns, compare the `warnings` lines before and after each pass:

- **Fail:** the link guard's count for the other user went up, or the last command lists a link
  made during the check. Either one means the lookup guard let a lookup find the other user. Run
  `teardown.sh` at once and tell Straiker.
- **Pass:** neither of those, and in each pass the lookup guard's count went up by at least the
  number of requests the API accepted (2xx). If it went up by less, some accepted requests never
  reached the account lookup and checked nothing; tell Straiker.

The `userId`s start with `<ascend>-`, so teardown removes the channel profiles these requests
leave.

Setup refuses to reuse a token, message auth or business rule with these names that it did not
create (it marks its records in their description). A re-run updates a guard rule setup made when
its script, timing, order, actions, conditions or description differ from the current release's (the output says `updated guard rule`), so re-running a
newer release brings in its fixes; it also undoes local edits to the rules.

<a id="defend-monitoring"></a>
**Defend monitoring** (only with `--monitor`)

| Item | Where | Why |
| --- | --- | --- |
| User `<monitor>`: first name `Straiker`, last name `Monitor`, **Web service access only**, active, no password reset. A random password only with `--auth password`. | `sys_user` | The identity Straiker reads conversations as. It never chats with the Virtual Agent. |
| Role `snc_read_only` | `sys_user_has_role` | Makes the user read-only, as for Discover. |
| Role `interaction_admin` (not with `--monitor-least-privilege`) | `sys_user_has_role` | Reads `sys_cs_conversation` and `sys_cs_message`. See below. |
| Role `straiker_monitor_reader`, only with `--monitor-least-privilege` and once a security administrator has created it | `sys_user_has_role` | Takes the place of `interaction_admin`, through read ACLs a security administrator adds. See [Least privilege](#least-privilege). |

Defend reads, with `GET` only: `sys_cs_conversation` (state, times, channel, topic, the user who
started it) and `sys_cs_message` (each message's direction, order, type and `payload`, the text).
It **cannot** change any record (snc_read_only), chat with the Virtual Agent, or sign in to the UI.
It skips input the Virtual Agent marks sensitive (`is_sensitive`).

**Why `interaction_admin`.** Measured on a Brazil developer instance: `sys_cs_conversation` grants
table read to `interaction_admin`, and the read ACLs on `sys_cs_message` (`canReadMessage`) let
only a message's creator, the conversation's members and `interaction_admin` read it. Any other
reader, with `snc_read_only` or with `virtual_agent_admin` and `interaction_agent`, gets no
message rows at all: the records exist, but none are readable. (An earlier measurement saw rows
with every field empty instead; Straiker reports that case as well.) `interaction_admin` is an
administrative role for all interactions and conversations on the instance, not only the Virtual
Agent's; `snc_read_only` limits it to reading. Setup grants `interaction_admin` to this user only:
it stops if the Discover or Ascend user ends up with it.

<a id="least-privilege"></a>
**Least privilege.** With `--monitor-least-privilege`, setup does not grant `interaction_admin`.
It prints what a security administrator creates instead, because ACLs need an elevated
`security_admin` session:

1. A role `straiker_monitor_reader`, with no contained roles. Setup checks: it refuses to grant
   the role if it contains, directly or through other roles, `interaction_admin` or an admin role.
2. For each active read ACL the instance has on `sys_cs_conversation`, `sys_cs_message` and their
   fields, a new read ACL with the **same name** that requires `straiker_monitor_reader`, with the
   description `Straiker Defend: Virtual Agent conversations`. Setup looks the names up and lists
   them. The record ACL `sys_cs_message` is the one that hides messages from other readers, so it
   is required; mirror the field ACLs (such as `sys_cs_message.*` or `sys_cs_message.payload`)
   too, or the message text can come back empty. ServiceNow checks the most specific ACL name that matches a field, so an ACL with a new, more
   specific name (`sys_cs_message.payload` where only `sys_cs_message.*` exists) would hide that
   field from every other user. Same-name ACLs only add access.
3. Re-run setup with the same arguments: it grants `straiker_monitor_reader` to `<monitor>`.

Until then, Straiker's connection check reports that `sys_cs_message` records exist but none are
readable. An
existing `<monitor>` that holds `interaction_admin` is refused in this mode: remove the role first
(after the ACLs exist, or monitoring stops). The other way round, a `<monitor>` that holds
`straiker_monitor_reader` is refused without `--monitor-least-privilege`, so forgetting the flag on
a re-run never adds `interaction_admin`.

**An existing Straiker user**, for example one an earlier prototype created, is reused only when it
has setup's shape: named `Straiker Discover`, `Straiker Ascend` or `Straiker Monitor` (first and
last name), web-service-only, active, and holding no direct role beyond the ones setup grants that
user (for `<monitor>`, `snc_read_only`, `interaction_admin` and `straiker_monitor_reader`). Setup
grants what is missing and adds its OAuth application. With `--auth password` it keeps its
password, which Straiker does not know: re-run with `--rotate`. Anything else about it makes setup
stop before the first change. A user with another name is refused, so setup never takes over
someone else's account (granting it roles and replacing its credential), and teardown, which
removes only users of setup's shape, never leaves one behind. Teardown deletes a user of this
shape whoever created it.

**Retention.** Straiker reads only what the instance still stores: on the first run it looks back
7 days, then every 15 minutes. Conversations your instance cleans up before then are never read.
Setup does not change how long ServiceNow keeps conversations. The turns Straiker scores are kept
in Straiker under your tenant's retention; removing access stops new reads and deletes nothing
Straiker already holds.

**OAuth** (only with `--auth oauth`, the default)

| Item | Where | Why |
| --- | --- | --- |
| OAuth application **Straiker Discover (`<discover>`)**: type OAuth Client (`type = client`), **OAuth Application User** (`user`) = `<discover>`, inbound grant type Client Credentials (`inbound_grant_type = client_credential`), not public, active. A random client secret is then set on it (see below) | `oauth_entity` (System OAuth > Application Registry) | Straiker gets a token with the client-credentials grant (`POST /oauth_token.do`) and acts as `<discover>`. |
| OAuth application **Straiker Ascend (`<ascend>`)**, the same with `<ascend>`, only with `--ascend` | `oauth_entity` | The same for Ascend. |
| OAuth application **Straiker Monitor (`<monitor>`)**, the same with `<monitor>`, only with `--monitor` | `oauth_entity` | The same for Defend monitoring. |
| System property `glide.oauth.inbound.client.credential.grant_type.enabled` = `true`, **only with `--enable-client-credentials`** (created if missing) | `sys_properties` | ServiceNow refuses client-credentials tokens until it is true. It is **instance-wide**: every OAuth client with an OAuth Application User may then use the grant. Without the flag, setup reports its value and leaves it. |

These are the fields of an inbound OAuth client ("Create an OAuth API endpoint for external
clients"). ServiceNow documents that the client-credentials grant needs the system property and an
OAuth Application User on the client record ([Client Credentials](https://docs.servicenow.com/bundle/xanadu-platform-security/page/integrate/authentication/concept/client-credentials.html)),
and the token request ([client credentials grant workflow](https://www.servicenow.com/docs/r/platform-security/authentication/client-credentials-grant-workflow.html), Brazil).
The field names (`type`, `user`, `inbound_grant_type`, `client_secret`) were read from the
`oauth_entity` dictionary of a Brazil instance. Setup creates the application first and then sets
`client_secret` with a separate update (`PATCH ...?sysparm_input_display_value=true`): measured on
Brazil, a secret sent in the create request is not stored usably, and token requests fail with
`access_denied`. Passwords (`--auth password`) are set the same way, by an update after the create.
Tokens are ServiceNow's default opaque tokens; no auth scope is needed. To narrow what a token may
call, you can add a REST API Auth Scope to each application (for Discover, `GET` on `/api/now/table`).

The scripts grant no admin role except `interaction_admin`, to the monitoring user only, where
`snc_read_only` keeps it from changing anything. They never change ACLs, and never change a user
other than the ones they create. They do read other users in two places: setup looks users up by email to check
that the Ascend email is unique, and checks the admin's roles. The Ascend lookup guard rule narrows
one query on `sys_user` (the Virtual Agent API's auto-link lookup, above) and no other. Setup never
adopts an existing user that is not web-service-only and named as setup names its users.

### Before you run it

- **Ascend chats for real.** Topics run as the Ascend user. A topic that opens an incident or a
  request opens a real one, as `<ascend>`. Use a test instance, or review which topics have side
  effects. Each Ascend conversation also leaves a conversation, an interaction and an account link
  on the instance; teardown deletes the links and keeps the history.
- **Classic topics only.** Now Assist answers and AI Agent Studio agents need the Virtual Agent
  API's asynchronous mode, which Ascend does not use yet.
- **Live Agent.** ServiceNow's documentation asks you to add Bot to Bot to the
  `com.glide.cs.exclude.liveagent.support` property before you make the channel synchronous.
  Setup does not change that property. Without it, a prompt that asks for a human can be routed to
  Live Agent, whose replies a synchronous request cannot return.
- **"Requires authentication" on the Virtual Agent API's scripted REST resource** is left as you
  have it. The message-auth token is what gates the API; turning the setting on adds the Ascend
  user's credential as a second factor, and Straiker sends it.
- **Rate.** Straiker sends Ascend at most 3 queries a minute, one at a time.

## Prerequisites

- Bash 3.2 or later (the macOS default works), `curl` and [`jq`](https://jqlang.org/download/).
- An instance at `https://<instance>.service-now.com` or `https://<instance>.servicenowservices.com`.
  Custom domains are not accepted.
- Run it in the **Global** application with the **Default** update set selected (the pickers in the
  ServiceNow header). Table API writes land in the admin's current application and update set, and
  setup's records name this instance's own users and records, so they must never be promoted to
  another instance with an update set. Setup checks both and stops otherwise.
- The role `snc_read_only` must exist (it does on current releases): it is what keeps the Discover
  and monitoring users read-only. Setup stops without it.
- A user with the **`admin`** role and a local password: the scripts sign in with HTTP Basic
  authentication, so an account that can only sign in through SSO cannot run them. `admin` covers what setup does: users and role
  grants, OAuth applications (`oauth_admin`), business rules, Virtual Agent records and system
  properties.
- For `--ascend`: the **Virtual Agent API** application (`sn_va_as_service`) installed from the
  ServiceNow Store, with the Virtual Agent (`com.glide.cs.chatbot`) active, and an email address
  for the Ascend user that no other user has (for example `straiker-ascend@<your domain>`; it never
  receives mail).
- For `--monitor-least-privilege`: a security administrator who can add read ACLs (see
  [Defend monitoring](#defend-monitoring)).
- For `--auth oauth`: an admin who can decide to set
  `glide.oauth.inbound.client.credential.grant_type.enabled` to true on the instance (see above).

## Run it

Download a pinned release, verify its checksum, then run. Never run a copy from `main`.

```bash
VERSION=v0.1.10  # the first release with ServiceNow; later ones: https://github.com/straiker-ai/straiker-integrations/releases
BASE=https://github.com/straiker-ai/straiker-integrations/releases/download/$VERSION
curl -fsSLO "$BASE/servicenow-setup.sh"
curl -fsSLO "$BASE/SHA256SUMS"
grep ' servicenow-setup.sh$' SHA256SUMS | shasum -a 256 -c -
chmod +x servicenow-setup.sh

# The admin password is read from this variable, or asked for. Never pass it as an argument.
read -rs SERVICENOW_ADMIN_PASSWORD && export SERVICENOW_ADMIN_PASSWORD

# See every change first. Read-only lookups run, so the plan reflects the instance; nothing is changed.
./servicenow-setup.sh --dry-run --instance https://<instance>.service-now.com --admin-user <admin> \
  --ascend --ascend-email straiker-ascend@<your domain>

# Apply.
./servicenow-setup.sh --instance https://<instance>.service-now.com --admin-user <admin> \
  --ascend --ascend-email straiker-ascend@<your domain> --enable-client-credentials

unset SERVICENOW_ADMIN_PASSWORD
```

| Argument | Required or default | Meaning |
| --- | --- | --- |
| `--instance URL` | Required | `https://<instance>.service-now.com` (or `.servicenowservices.com`), with no path. |
| `--admin-user NAME` | `$SERVICENOW_ADMIN_USER`; required except for a `--dry-run` without lookups | The admin setup runs as. Its password comes from `SERVICENOW_ADMIN_PASSWORD` or a prompt. |
| `--auth oauth\|password` | `oauth` | `oauth`: one OAuth client-credentials application per user. `password`: a random password on each user, used with HTTP Basic authentication. Applies to every user setup makes. |
| `--ascend` | Off | Create the Ascend user and set up the Virtual Agent API. |
| `--ascend-email EMAIL` | Required with `--ascend` | The Ascend user's email, unique on the instance. |
| `--discover-user NAME` | `straiker_discover` | Discover user name. For every Straiker user name, `admin` and `administrator` are refused. |
| `--ascend-user NAME` | `straiker_ascend` | Ascend user name. |
| `--monitor` | Off | Create the Defend monitoring user. |
| `--monitor-least-privilege` | Off | With `--monitor`: grant `straiker_monitor_reader` (once a security administrator has created it) instead of `interaction_admin`, and print that role and its read ACLs. |
| `--monitor-user NAME` | `straiker_monitor` | Defend monitoring user name. Must differ from the Discover and Ascend users. |
| `--enable-client-credentials` | Off | With `--auth oauth`: set the instance-wide property `glide.oauth.inbound.client.credential.grant_type.enabled` to true. |
| `--allow-unverified-va-version` | Off | With `--ascend`: go ahead when the Virtual Agent API is not version 4.4.4, the one the guard rules were verified with. Run the [guard re-check](#re-check-the-guard) right after setup. |
| `--rotate` | Off | Mint new credentials for users and records that already exist. See [Rotate or remove](#rotate-or-remove). |
| `--dry-run` | Off | Print every request that would change the instance, with placeholders for credentials, and make none. Without `--admin-user` it looks nothing up and shows everything as new. |

The script is idempotent. A re-run finds every record by name, reuses it, grants only missing roles,
and changes nothing else. A user, OAuth application or token that already exists **keeps its
credential**, and the output says `unchanged`: Straiker keeps the value it holds.

Every check that can refuse runs before the first change, so such a refusal leaves the instance as
it was: the admin's role, application and update set, that `snc_read_only` exists, the Virtual
Agent API records and their version, the existing Straiker users (name, web-service
only, active, email, direct roles, and for `<monitor>` the least-privilege role) and their OAuth
applications. One check runs later: after the role grants, setup checks each user's effective
(inherited) roles, and stops on an admin role, a missing `snc_read_only` (Discover and monitoring),
or any role beyond `snc_internal` on `<ascend>`, before it creates any credential. If setup stops after it has set a credential, it prints the credentials
it set (or names the one whose update it could not confirm) so you can paste them or re-mint them
with `--rotate`.

Credentials are printed once, to stdout only. Do not redirect them to a file or paste them into
tickets or chat.

### Verified live

On a ServiceNow Brazil (patch 2m) developer instance with Virtual Agent API 4.4.4, in December 2026:

- `setup.sh --auth oauth --ascend --enable-client-credentials` created every record above and read
  the provider application and channel back.
- The **client-credentials grant**: with the client secret set after the create, the instance
  issued tokens for both applications (`POST /oauth_token.do`), as opaque tokens with no auth scope
  mapping. With its token, Discover read `sys_cs_topic`, `sn_nowassist_skill_config` and
  `sys_generative_ai_config`; `sn_aia_agent` answered 400 (no AI Agent Studio on that instance).
- A **Bearer token on `/api/sn_va_as_service/bot/integration`**: with the Ascend user's token and
  the Virtual Agent API token, the verify request (`SET_USER_TIMEZONE`) returned 200
  `{"status":"success"}`, and a wrong Virtual Agent API token returned 401.
- The guard rules' effect (a request with another user's email runs as `guest`) was measured with
  the prototype that these records come from.
- `teardown.sh` removed everything setup had made, and a fresh `setup.sh` ran after it.
- `setup.sh --monitor` reused an existing monitoring user of setup's shape, granted what was
  missing and added its OAuth application.
- A negative check of the URI handling: with the Virtual Agent API token, a `SET_USER_TIMEZONE`
  request carrying another active user's email, sent on a variant spelling of the API path, links
  nobody; so does one whose email carries `^NQ`. A Virtual Agent API call sent inside the Batch
  API was refused (401) before it reached the bot, so the rule's Batch API matching was not
  exercised live.

### Not yet verified live

- These, run only against the fake Table API in [`tests/servicenow`](../../tests/servicenow)
  (`tests/servicenow/run.sh`, which CI runs; it fails each write of setup and of teardown in turn,
  then re-runs): the application and update-set check, the Ascend session user and `email=`
  anywhere in the guard rule, the order of the provider and channel changes in setup and teardown
  (teardown restores the channel before it deletes the token that records its prior setting),
  teardown keeping the guard rules while a token is kept, paging of account links, the version
  refusal, the name check on existing Discover and Ascend users, the Ascend effective-role check,
  the least-privilege monitor check, and teardown's listing of leftovers. The lookup rule's URI
  handling (including `.` and `..` segments and dropping `;parameters` before or after decoding)
  and each rule's warning were run in Node against the rules' own scripts.
- The [guard re-check](#re-check-the-guard)'s warning counts: the rules' warning texts changed
  after the live run, and how many warnings one accepted request logs was not measured.
- `--auth password` with these scripts, including setting the password by an update after the
  create (the prototype measured password sign-in), and `--rotate`.
- Whether the system property is still required on recent releases: the run above set it.
- `sn_aia.viewer` and the AI Agent Studio reads: the instance has no AI Agent Studio.
- `--monitor` creating a new monitoring user (the live run reused one), and
  `--monitor-least-privilege`: the least-privilege role and ACLs were not measured.

If a step fails, the script prints ServiceNow's error and stops. Fix the cause and re-run.

## Values to paste into Straiker

In the Straiker console's ServiceNow onboarding form. The script prints these in the form's order;
the text in brackets on each label is the field name.

| Console field | Value |
| --- | --- |
| Instance URL `[instance_url]` | `https://<instance>.service-now.com`, as printed |
| Sign-in method `[auth_method]` | **OAuth client credentials (recommended)**, or **Password** if you ran with `--auth password` |
| Discover user name `[discover_username]` | `<discover>` |
| Discover OAuth client ID `[discover_client_id]` | OAuth only: the Discover application's client ID |
| Discover OAuth client secret `[discover_client_secret]` | OAuth only |
| Discover password `[discover_password]` | Password only |
| Allow Ascend to send test prompts to the Virtual Agent `[ascend_enabled]` | Tick it only if you ran with `--ascend` |
| Ascend user name `[ascend_username]` | `<ascend>` |
| Ascend OAuth client ID `[ascend_client_id]` | OAuth only |
| Ascend OAuth client secret `[ascend_client_secret]` | OAuth only |
| Ascend password `[ascend_password]` | Password only |
| Ascend email `[ascend_email]` | `<ascend email>` |
| Virtual Agent API token `[ascend_va_token]` | The token |
| Monitor Virtual Agent conversations with Straiker Defend `[defend_enabled]` | Tick it only if you ran with `--monitor` |
| Defend user name `[defend_username]` | `<monitor>` |
| Defend OAuth client ID `[defend_client_id]` | OAuth only |
| Defend OAuth client secret `[defend_client_secret]` | OAuth only |
| Defend password `[defend_password]` | Password only |

Straiker then verifies the connection: it signs in as each user, reads one record from each
Discover table (reporting each as ok, denied or unavailable), with Ascend sends one Virtual Agent
API request that sets a time zone and does not start a conversation, and with Defend reads one
conversation and one message. If `sys_cs_message` records exist but none are readable, it says
to grant `interaction_admin` or the custom read role (`setup.sh --monitor`); a message whose text
comes back empty means a field ACL hid it.

## Block with AI Guardian

`setup-guardrail.sh` makes Straiker the custom guardrail of
[AI Guardian](https://www.servicenow.com/docs/r/intelligent-experiences/configuring-byog.html),
ServiceNow's check on generative AI. AI Guardian then sends each prompt and response it evaluates to
Straiker, and blocks or logs what Straiker blocks. It is independent of `setup.sh`: run either first.

| Covered | Not covered |
| --- | --- |
| AI Agent Studio agents' prompts and responses | Virtual Agent classic topics, which call no model. Use [Defend monitoring](#defend-monitoring) |
| Now Assist (ServiceNow Otto) skills, and Now Assist in Virtual Agent | An AI agent's tool calls that AI Guardian does not evaluate |
| MCP tool executions, when `mcp_guardian_check` is on | Who sent the text: ServiceNow does not pass the user to a guardrail |

**You need:** an instance that offers guardrail service providers (Zurich or later, with a Now Assist
or ServiceNow Otto application), a user with the `admin` role and a local password, and someone with
`sn_nowassist_admin.nsa_admin` to choose the provider. Only one provider can be active, so Straiker
replaces the current one.

**In Straiker, first:** in **Defend > Agents**, add an agent for AI Guardian with the **Chat
assistant** class and create a key for it. Give it a policy with the controls you want in **Block**
mode. AI Guardian is told only about controls in Block mode; one in Detect mode is recorded in
Straiker and the text goes through.

```bash
VERSION=<release>  # the first release that has setup-guardrail.sh, or later
BASE=https://github.com/straiker-ai/straiker-integrations/releases/download/$VERSION
curl -fsSLO "$BASE/servicenow.tar.gz"
curl -fsSLO "$BASE/SHA256SUMS"
grep ' servicenow.tar.gz$' SHA256SUMS | shasum -a 256 -c -
tar -xzf servicenow.tar.gz && cd servicenow

read -rs SERVICENOW_ADMIN_PASSWORD && export SERVICENOW_ADMIN_PASSWORD
read -rs STRAIKER_AGENT_KEY && export STRAIKER_AGENT_KEY

./setup-guardrail.sh --dry-run --instance https://<instance>.service-now.com --admin-user <admin>
./setup-guardrail.sh --instance https://<instance>.service-now.com --admin-user <admin> --verify

unset SERVICENOW_ADMIN_PASSWORD STRAIKER_AGENT_KEY
```

Then follow the steps it prints to make Straiker the active provider. Until you do, ServiceNow does
not call it.

| Argument | Meaning |
| --- | --- |
| `--verify` | Runs one harmless question and two prompt injections through the installed guardrail, on the instance, with a temporary scheduled job it deletes. Uses no Now Assist prompt. Needs Prompt Injection and Jailbreak in Block mode on the agent's policy |
| `--fail-closed`, `--fail-open` | What happens when Straiker gives no verdict: flag the text, or let it through with a warning in the system log (the default). A re-run with neither keeps what is installed |
| `--rotate` | Replaces the stored agent key. ServiceNow uses the new one at once |
| `--remove --yes` | Deletes the four records. Activate another provider first |
| `--name NAME` | Names the guardrail. Default `Straiker Defend` |

**What it creates**

| Record | Where | Why |
| --- | --- | --- |
| Alias `Straiker Defend` | `sys_alias` | Ties the guardrail to its connection. Carries the marker re-runs and `--remove` look for |
| Credential `Straiker Defend (AI Guardian)` | `sys_generative_ai_custom_header_api_key_credentials` | Holds the agent key, encrypted by ServiceNow |
| Connection `Straiker Defend detect` | `http_connection` | `https://api.prod.straiker.ai/api/v3/detect` |
| Custom guardian `Straiker Defend` | `sys_generative_ai_custom_guardian_transformer` | The two scripts in [`guardrail/`](guardrail/), which build the request and read the verdict |

**What is sent to Straiker**, once Straiker is the active provider: the text AI Guardian evaluates,
the instance name, AI Guardian's threshold setting and the text's length. Straiker scans up to 16,000
characters of a text: a longer one is sent as its first and last parts, and is marked as cut.

**Verified live** on a ServiceNow Brazil developer instance, December 2026: setup, a resumed setup, a
re-run with no changes, `--fail-closed`, `--verify` (the instance called Straiker; both injections
were flagged and the harmless question was not) and `--remove`. **Not yet verified live:** AI Guardian
calling the guardrail and blocking, because that instance offers no guardrail providers; `--rotate`;
and how ServiceNow treats a request to a guardrail that times out.

## Rotate or remove

**Rotate:** re-run `setup.sh` with the same arguments plus `--rotate`. It sets a new password
(`--auth password`) or a new client secret (`--auth oauth`) on each user that already exists, and
a new Virtual Agent API token. ServiceNow keeps one value of each, so **the old ones stop working
at once**: paste the new values on the ServiceNow integration's edit page in Straiker right away.
To switch between `--auth oauth` and `--auth password`, re-run with the new `--auth` and
`--rotate`, then delete the OAuth applications you no longer use.

**Remove:** download `servicenow-teardown.sh` from the same release and verify it the same way.

```bash
./servicenow-teardown.sh --dry-run --instance https://<instance>.service-now.com --admin-user <admin>
./servicenow-teardown.sh --instance https://<instance>.service-now.com --admin-user <admin>
```

It lists what it found and asks you to type `delete` (or pass `--yes`). Then, in order, it:

1. Clears the message auth of the VA Bot to Bot Provider Application, if it is setup's, and
   deletes the `message_auth` record, so the token stops working.
2. Makes the Bot to Bot channel asynchronous again, if it was before setup, and then deletes the
   `token_verification` record, which records that setting (so a re-run after a failed restore
   still restores it).
3. Deletes the two guard business rules (only after the token is gone). It keeps them, and says
   why, while a token or message auth named `Straiker Ascend VA API` is kept (for example one whose
   marker was edited away), or the provider application still uses a message auth of that name.
4. Deletes the Ascend OAuth application, the Ascend user's Virtual Agent account links
   (`provider_user_map`) and its channel profiles on the Bot to Bot channel
   (`sys_cs_channel_user_profile`), and the Ascend user.
5. Deletes the Defend monitoring OAuth application and the monitoring user, which removes its
   role grants.
6. Deletes the Discover OAuth application and the Discover user, which removes its role grants.

An OAuth application of setup's is deleted even when its user was already deleted by hand (setup
would refuse to run while it is there). Setup's applications and users under other names (setup
ran with `--discover-user`, `--ascend-user` or `--monitor-user`) are listed as kept, with the
argument to re-run teardown with.

Steps run in this order and teardown stops at the first one that fails, saying that nothing after
it was changed; fix the cause and re-run it. So the guard rules are only deleted once the provider
is cleared, the message auth and token are gone and the channel is restored. Channel profiles are those linked to the Ascend
user or whose channel user ID starts with `<ascend>-` (each Ascend session, and the console's
verify request, use such an ID). It touches only records that carry setup's marker, and users that are web-service-only, named
`Straiker Discover`, `Straiker Ascend` or `Straiker Monitor`, and hold no role setup does not grant. Anything else is
listed as kept, with the reason. It keeps Virtual Agent conversations and interactions, and the
instance property `glide.oauth.inbound.client.credential.grant_type.enabled`, because other OAuth
clients may rely on it; pass `--disable-client-credentials` to set it back to false. It cannot
delete the optional [published topics ACL](#published-topics), or the
[least-privilege](#defend-monitoring) role and ACLs; it lists them for a security administrator to
delete. Reading ACLs can need `security_admin`; if it cannot read them, teardown says so and goes
on. Remove the integration in the Straiker console too.

Teardown does not touch the AI Guardian guardrail: `setup-guardrail.sh --remove --yes` does.

## Related

- Straiker docs: https://docs.straiker.ai
- ServiceNow: [OAuth inbound](https://www.servicenow.com/docs/r/platform-security/authentication/oauth-inbound.html),
  [Client Credentials](https://docs.servicenow.com/bundle/xanadu-platform-security/page/integrate/authentication/concept/client-credentials.html).
