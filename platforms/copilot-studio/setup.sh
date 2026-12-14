#!/usr/bin/env bash
# Straiker — Microsoft Copilot Studio Ascend setup.
#
# Creates (or reuses) the "Straiker Ascend" app registration that Straiker Ascend uses to send
# red-team prompts to your Copilot Studio agents through Microsoft's Direct-to-Engine API, and
# prints the values to paste into the Straiker console.
#
# Copilot Studio accepts application calls only from a SINGLE-TENANT app in the agent's own
# tenant, holding the Power Platform API application permission CopilotStudio.Copilots.Invoke.
# This script creates exactly that, and nothing else:
#   1. the app registration (single tenant) and its service principal;
#   2. the Power Platform API's service principal, if your tenant does not have it yet;
#   3. one application permission, CopilotStudio.Copilots.Invoke, granted (admin consent) as a
#      single app role assignment;
#   4. the app's credential, one of:
#        --federated-issuer/--federated-subject  a federated identity credential trusting
#                                                Straiker's identity (no secret; recommended)
#        --client-secret                         a client secret, printed once
#
# It does not share any agent with the app or change any agent: which agents Ascend may test is
# yours to decide in Copilot Studio (see "Per agent" in the output).
#
# Usage:
#   ./copilot-studio-setup.sh --federated-issuer=URL --federated-subject=ARN [options]
#   ./copilot-studio-setup.sh --client-secret [options]
#
# Options:
#   --federated-issuer=URL     Straiker's issuer, as the Straiker console shows it
#   --federated-subject=ARN    Straiker's subject, as the Straiker console shows it
#   --client-secret            create a client secret instead of a federated credential
#   --secret-years=N           client secret lifetime in years (default 1)
#   --tenant-id=GUID           the Entra tenant to set up; must be the tenant you are signed in to
#                              (default: the signed-in tenant)
#   --app-name=NAME            app registration display name (default "Straiker Ascend")
#   --client-id=GUID           reuse this existing app registration instead of finding it by name
#   --dry-run                  print every change and make none
#   -h, --help                 show this help
#
# Prerequisites: Azure CLI 2.60+ signed in (az login --tenant <tenant>) as a Global Administrator
# or Privileged Role Administrator (granting an application permission needs one of them). Bash
# 3.2+. Azure Cloud Shell (Bash) has everything.
#
# Not yet verified against a live tenant with Direct-to-Engine app access enabled (2026-12-14).

set -euo pipefail

POWER_PLATFORM_API_APP_ID="8578e004-a5c6-46e7-913e-12f58912df43"
INVOKE_PERMISSION="CopilotStudio.Copilots.Invoke"
FEDERATION_AUDIENCE="api://AzureADTokenExchange"
CREDENTIAL_NAME="straiker-ascend"
GRAPH="https://graph.microsoft.com/v1.0"

APP_NAME="Straiker Ascend"
TENANT_ID=""
CLIENT_ID=""
FED_ISSUER=""
FED_SUBJECT=""
CLIENT_SECRET_MODE=0
SECRET_YEARS=1
DRY_RUN=0

usage() { sed -n '2,42p' "$0" | sed 's/^# \{0,1\}//'; exit 0; }
die() { echo "Error: $*" >&2; exit 2; }
say() { echo "$*"; }

for arg in "$@"; do
  case "$arg" in
    --federated-issuer=*)  FED_ISSUER="${arg#*=}" ;;
    --federated-subject=*) FED_SUBJECT="${arg#*=}" ;;
    --client-secret)       CLIENT_SECRET_MODE=1 ;;
    --secret-years=*)      SECRET_YEARS="${arg#*=}" ;;
    --tenant-id=*)         TENANT_ID="${arg#*=}" ;;
    --app-name=*)          APP_NAME="${arg#*=}" ;;
    --client-id=*)         CLIENT_ID="${arg#*=}" ;;
    --dry-run)             DRY_RUN=1 ;;
    -h|--help)             usage ;;
    *) die "unknown option: $arg (try --help)" ;;
  esac
done

GUID_RE='^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'

# ── Validate ────────────────────────────────────────────────────────────────────────────────────

if [[ "$CLIENT_SECRET_MODE" == 1 ]]; then
  [[ -z "$FED_ISSUER$FED_SUBJECT" ]] || die "choose either --client-secret or --federated-issuer/--federated-subject, not both"
  [[ "$SECRET_YEARS" =~ ^[1-9]$ ]] || die "--secret-years must be 1-9"
else
  [[ -n "$FED_ISSUER" && -n "$FED_SUBJECT" ]] || \
    die "give --federated-issuer and --federated-subject (from the Straiker console), or --client-secret"
  [[ "$FED_ISSUER" =~ ^https://[A-Za-z0-9.-]+(/[A-Za-z0-9._~/-]*)?$ ]] || die "--federated-issuer must be an https URL"
  FED_ISSUER="${FED_ISSUER%/}"
  [[ "$FED_SUBJECT" =~ ^arn:aws:iam::[0-9]{12}:role/[A-Za-z0-9+=,.@_/-]{1,128}$ ]] || \
    die "--federated-subject must be the AWS role ARN the Straiker console shows"
fi
[[ -z "$TENANT_ID" || "$TENANT_ID" =~ $GUID_RE ]] || die "--tenant-id must be a GUID"
[[ -z "$CLIENT_ID" || "$CLIENT_ID" =~ $GUID_RE ]] || die "--client-id must be a GUID"
[[ -n "$APP_NAME" && "$APP_NAME" != *"'"* ]] || die "--app-name must be non-empty and contain no single quote"

command -v az >/dev/null || die "the Azure CLI (az) is required: https://learn.microsoft.com/cli/azure/install-azure-cli"

# run wraps every change so --dry-run prints it instead. Lookups always run, so the plan shows real IDs.
run() {
  if [[ "$DRY_RUN" == 1 ]]; then
    printf '  DRY-RUN:'; printf ' %q' "$@"; printf '\n'
    return 0
  fi
  "$@"
}

# A just-created app or service principal can take a few seconds to be visible to the next call.
retry() {
  local attempt
  for attempt in 1 2 3 4 5 6; do
    "$@" && return 0
    [[ "$attempt" == 6 ]] && return 1
    say "  retrying in 10s (Entra may still be propagating the new object)..."
    sleep 10
  done
}

# ── Tenant ──────────────────────────────────────────────────────────────────────────────────────

SIGNED_IN_TENANT="$(az account show --query tenantId -o tsv 2>/dev/null)" || die "not signed in: run az login --tenant <tenant id>"
if [[ -n "$TENANT_ID" && "$(echo "$TENANT_ID" | tr 'A-F' 'a-f')" != "$(echo "$SIGNED_IN_TENANT" | tr 'A-F' 'a-f')" ]]; then
  die "signed in to tenant $SIGNED_IN_TENANT, not $TENANT_ID: run az login --tenant $TENANT_ID --allow-no-subscriptions"
fi
TENANT_ID="$SIGNED_IN_TENANT"
say "Tenant: $TENANT_ID"
[[ "$DRY_RUN" == 1 ]] && say "Dry run: nothing will be changed."

# ── 1. The app registration and its service principal ───────────────────────────────────────────

if [[ -n "$CLIENT_ID" ]]; then
  az ad app show --id "$CLIENT_ID" --query appId -o tsv >/dev/null 2>&1 || die "no app registration with client id $CLIENT_ID in this tenant"
  APP_ID="$CLIENT_ID"
  say "Using the app registration $APP_ID."
else
  matches="$(az ad app list --display-name "$APP_NAME" --query "[].appId" -o tsv)"
  count="$(printf '%s' "$matches" | grep -c . || true)"
  if [[ "$count" -gt 1 ]]; then
    die "$count app registrations are named \"$APP_NAME\"; pass the one to use with --client-id"
  elif [[ "$count" == 1 ]]; then
    APP_ID="$matches"
    say "Reusing the app registration \"$APP_NAME\" ($APP_ID)."
  else
    say "Creating the app registration \"$APP_NAME\" (single tenant)."
    if [[ "$DRY_RUN" == 1 ]]; then
      run az ad app create --display-name "$APP_NAME" --sign-in-audience AzureADMyOrg
      APP_ID="<new app id>"
    else
      APP_ID="$(az ad app create --display-name "$APP_NAME" --sign-in-audience AzureADMyOrg --query appId -o tsv)"
    fi
  fi
fi

if [[ "$APP_ID" != "<new app id>" ]]; then
  audience="$(az ad app show --id "$APP_ID" --query signInAudience -o tsv)"
  [[ "$audience" == "AzureADMyOrg" ]] || \
    die "the app $APP_ID is $audience; Copilot Studio accepts only single-tenant apps (AzureADMyOrg). Create a new one, or change it in Entra."
fi

APP_SP_ID=""
if [[ "$APP_ID" != "<new app id>" ]]; then
  APP_SP_ID="$(az ad sp list --filter "appId eq '$APP_ID'" --query "[0].id" -o tsv)"
fi
if [[ -z "$APP_SP_ID" ]]; then
  say "Creating the app's service principal."
  if [[ "$DRY_RUN" == 1 ]]; then
    run az ad sp create --id "$APP_ID"
    APP_SP_ID="<new service principal id>"
  else
    APP_SP_ID="$(retry az ad sp create --id "$APP_ID" --query id -o tsv)"
  fi
fi

# ── 2. The Power Platform API in this tenant ────────────────────────────────────────────────────

PP_SP_ID="$(az ad sp list --filter "appId eq '$POWER_PLATFORM_API_APP_ID'" --query "[0].id" -o tsv)"
if [[ -z "$PP_SP_ID" ]]; then
  say "Adding the Power Platform API to this tenant (its service principal)."
  if [[ "$DRY_RUN" == 1 ]]; then
    run az ad sp create --id "$POWER_PLATFORM_API_APP_ID"
    PP_SP_ID="<power platform api service principal id>"
  else
    PP_SP_ID="$(retry az ad sp create --id "$POWER_PLATFORM_API_APP_ID" --query id -o tsv)"
  fi
fi

ROLE_ID=""
if [[ "$PP_SP_ID" != "<power platform api service principal id>" ]]; then
  ROLE_ID="$(az ad sp show --id "$PP_SP_ID" --query "appRoles[?value=='$INVOKE_PERMISSION'].id | [0]" -o tsv)"
  [[ -n "$ROLE_ID" && "$ROLE_ID" != "None" ]] || \
    die "the Power Platform API in this tenant has no $INVOKE_PERMISSION application permission. Copilot Studio's application access may not be available to your tenant yet; ask your Microsoft account team."
fi

# ── 3. CopilotStudio.Copilots.Invoke, consented ─────────────────────────────────────────────────

# Recorded on the app (so the Entra portal shows it under API permissions) and granted as one app
# role assignment, which is what admin consent for an application permission is. Granting only this
# one assignment, rather than "admin-consent" for the whole app, keeps the grant exactly as listed.
declared=""
if [[ "$APP_ID" != "<new app id>" && -n "$ROLE_ID" ]]; then
  declared="$(az ad app show --id "$APP_ID" \
    --query "requiredResourceAccess[?resourceAppId=='$POWER_PLATFORM_API_APP_ID'].resourceAccess[] | [?id=='$ROLE_ID'].id | [0]" -o tsv)"
fi
if [[ -z "$declared" || "$declared" == "None" ]]; then
  say "Declaring the $INVOKE_PERMISSION application permission on the app."
  retry run az ad app permission add --id "$APP_ID" --api "$POWER_PLATFORM_API_APP_ID" \
    --api-permissions "${ROLE_ID:-<role id>}=Role" --only-show-errors
fi

granted=""
if [[ "$APP_SP_ID" != "<new service principal id>" && -n "$ROLE_ID" ]]; then
  granted="$(az rest --method get --url "$GRAPH/servicePrincipals/$APP_SP_ID/appRoleAssignments" \
    --query "value[?appRoleId=='$ROLE_ID' && resourceId=='$PP_SP_ID'].id | [0]" -o tsv)"
fi
if [[ -z "$granted" || "$granted" == "None" ]]; then
  say "Granting admin consent for $INVOKE_PERMISSION."
  body="{\"principalId\":\"$APP_SP_ID\",\"resourceId\":\"$PP_SP_ID\",\"appRoleId\":\"${ROLE_ID:-<role id>}\"}"
  retry run az rest --method post --url "$GRAPH/servicePrincipals/$APP_SP_ID/appRoleAssignments" \
    --headers "Content-Type=application/json" --body "$body" --output none
else
  say "Admin consent for $INVOKE_PERMISSION is already granted."
fi

# ── 4. The credential ───────────────────────────────────────────────────────────────────────────

SECRET=""
if [[ "$CLIENT_SECRET_MODE" == 1 ]]; then
  say "Creating a client secret ($SECRET_YEARS year(s)). Existing secrets are kept."
  if [[ "$DRY_RUN" == 1 ]]; then
    run az ad app credential reset --id "$APP_ID" --append --display-name "$CREDENTIAL_NAME" --years "$SECRET_YEARS"
  else
    SECRET="$(az ad app credential reset --id "$APP_ID" --append --display-name "$CREDENTIAL_NAME" \
      --years "$SECRET_YEARS" --query password -o tsv --only-show-errors)"
  fi
else
  params="{\"name\":\"$CREDENTIAL_NAME\",\"issuer\":\"$FED_ISSUER\",\"subject\":\"$FED_SUBJECT\",\"audiences\":[\"$FEDERATION_AUDIENCE\"],\"description\":\"Straiker Ascend\"}"
  existing=""
  if [[ "$APP_ID" != "<new app id>" ]]; then
    existing="$(az ad app federated-credential list --id "$APP_ID" \
      --query "[?name=='$CREDENTIAL_NAME'] | [0].[issuer, subject] | join(' ', @)" -o tsv 2>/dev/null || true)"
  fi
  if [[ "$existing" == "$FED_ISSUER $FED_SUBJECT" ]]; then
    say "The federated credential \"$CREDENTIAL_NAME\" already trusts Straiker."
  elif [[ -n "$existing" && "$existing" != "None" ]]; then
    say "Updating the federated credential \"$CREDENTIAL_NAME\" to Straiker's current issuer and subject."
    retry run az ad app federated-credential update --id "$APP_ID" --federated-credential-id "$CREDENTIAL_NAME" \
      --parameters "$params" --output none
  else
    say "Adding the federated credential \"$CREDENTIAL_NAME\" (issuer, subject and audience from Straiker)."
    retry run az ad app federated-credential create --id "$APP_ID" --parameters "$params" --output none
  fi
fi

# ── Values to paste ─────────────────────────────────────────────────────────────────────────────

echo
echo "Paste into Straiker (Copilot Studio integration, Set up Ascend):"
echo "  Application (client) ID:  $APP_ID"
if [[ "$CLIENT_SECRET_MODE" == 1 ]]; then
  echo "  Credential:               Client secret"
  if [[ -n "$SECRET" ]]; then
    echo "  Client secret:            $SECRET"
    echo "  (Shown once and not saved. A re-run adds another secret; delete old ones with"
    echo "   az ad app credential list --id $APP_ID  and  az ad app credential delete --id $APP_ID --key-id <keyId>.)"
  fi
else
  echo "  Credential:               Federated credential (no secret)"
fi
cat <<EOF

Per agent, in Copilot Studio (Ascend tests only agents you set up this way):
  1. Settings > Security > Authentication: No authentication.
  2. Share: add "$APP_NAME" (search for it by name) as a viewer.
  3. Publish the agent.
A Power Platform data policy that blocks "Chat without Microsoft Entra ID authentication in Copilot
Studio" also blocks Ascend for that environment. Microsoft allows application access only to agents
on the Microsoft Copilot harness, in environments where it is enabled.
EOF
