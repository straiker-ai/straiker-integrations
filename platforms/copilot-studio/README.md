# Microsoft Copilot Studio

`setup.sh` creates the **Straiker Ascend** app registration in your Entra tenant, the app Straiker
Ascend uses to send red-team prompts to your Copilot Studio agents. It prints the values to paste
into the Straiker console. Discover and Defend need no script: they use the admin consent you grant
from the console.

Copilot Studio accepts application calls to an agent (Microsoft's Direct-to-Engine API) only from a
**single-tenant** app in the agent's own tenant. Straiker's own Copilot Studio app is multi-tenant,
so it cannot be used for Ascend, and you register this one instead.

The app proves who it is in one of two ways:

- **Federated credential (recommended).** The app trusts Straiker's identity, by issuer and subject,
  so no secret exists anywhere. Straiker can sign in as the app only in your tenant: Straiker
  always requests tokens in the tenant your admin consented from.
- **Client secret.** For tenants whose policy does not allow federated credentials. The script
  prints it once; Straiker stores it encrypted and never shows it again.

## What this connects

| Product | What it does with this access |
| --- | --- |
| Discover | Not used. Discover uses the admin consent granted from the Straiker console. |
| Ascend | Sends red-team test prompts to the Copilot Studio agents you share with the app, and reads their replies. Each turn is a normal agent conversation, billed in Copilot Credits to the agent's environment. |
| Defend | Not used. Defend uses the admin consent granted from the Straiker console. |

## What it creates in your account

| Item | Where | Why |
| --- | --- | --- |
| App registration **Straiker Ascend**, sign-in audience *My organization only* (`AzureADMyOrg`) | Entra ID, your tenant | The identity Ascend calls agents as. Copilot Studio refuses multi-tenant apps. |
| Service principal for that app | Entra ID, your tenant | Lets the app sign in and hold the permission below. |
| Service principal for the **Power Platform API** (`8578e004-a5c6-46e7-913e-12f58912df43`), only if your tenant has none | Entra ID, your tenant | Microsoft's first-party API that owns the permission below. Creating it adds the API to your tenant; it grants nothing. |
| Application permission **CopilotStudio.Copilots.Invoke** on the Power Platform API, declared on the app and granted (admin consent) as one app role assignment | Entra ID, your tenant | Allows the app to invoke an agent. On its own it reaches no agent: Copilot Studio also requires the agent to be shared with the app. |
| Federated identity credential `straiker-ascend` (issuer and subject from the Straiker console, audience `api://AzureADTokenExchange`), or a client secret named `straiker-ascend` | The app registration | The app's credential. |

It never shares an agent with the app, never changes an agent or environment, and grants no
Microsoft Graph, Dataverse or Azure permission. The app cannot read data, transcripts or
configuration; it can only hold the conversations Copilot Studio lets it.

### Per agent

Ascend tests an agent only when you set it up in Copilot Studio:

1. **Settings > Security > Authentication: No authentication.** Microsoft accepts application calls
   only for agents that do not require a user to sign in.
2. **Share** the agent with **Straiker Ascend** (search for it by name) as a viewer.
3. **Publish** the agent.

Review the agent's other channels when you switch it to No authentication: sharing it with the app
does not secure a public channel such as the demo website. A Power Platform data policy that blocks
*Chat without Microsoft Entra ID authentication in Copilot Studio* also blocks Ascend in that
environment. Standard-harness agents cannot be tested this way: Microsoft allows application access
only to agents on the Microsoft Copilot harness.

## Prerequisites

- Azure CLI 2.60 or later, signed in to the agents' tenant: `az login --tenant <tenant id> --allow-no-subscriptions`.
  Azure Cloud Shell (Bash) has everything.
- Run as an **Application Administrator** or **Cloud Application Administrator** (or a Global
  Administrator): granting an application permission on an API other than Microsoft Graph needs one
  of them.
- Copilot Studio application (service-to-service) access must be available to your tenant and to the
  agents' environments. Microsoft enables it per tenant or environment, and only for agents on the
  Microsoft Copilot harness: standard-harness agents accept signed-in users only. If the script
  reports that the Power Platform API has no `CopilotStudio.Copilots.Invoke` permission, or Ascend
  reports *App-only S2S access is not enabled for this environment*, ask your Microsoft account team.
- The Copilot Studio integration in Straiker, with admin consent granted, and its **Set up Ascend**
  step open (it shows the federated credential's issuer and subject).

## Run it

Download a pinned release, verify its checksum, then run. Never run a copy from `main`. The Straiker
console's **Set up Ascend** step shows this command with your values filled in.

```bash
VERSION=v0.1.0   # the latest release: https://github.com/straiker-ai/straiker-integrations/releases
BASE=https://github.com/straiker-ai/straiker-integrations/releases/download/$VERSION
curl -fsSLO "$BASE/copilot-studio-setup.sh"
curl -fsSLO "$BASE/SHA256SUMS"
grep ' copilot-studio-setup.sh$' SHA256SUMS | shasum -a 256 -c -
chmod +x copilot-studio-setup.sh

# See every change first; nothing is modified.
./copilot-studio-setup.sh --dry-run \
  --federated-issuer=<issuer from the console> --federated-subject=<subject from the console>

# Apply.
./copilot-studio-setup.sh \
  --federated-issuer=<issuer from the console> --federated-subject=<subject from the console>
```

| Flag | Required or default | Meaning |
| --- | --- | --- |
| `--federated-issuer=URL` | Required for a federated credential | Straiker's issuer, as the console shows it. |
| `--federated-subject=ARN` | Required for a federated credential | Straiker's subject (an AWS role ARN), as the console shows it. |
| `--client-secret` | Instead of the two above | Create a client secret instead of a federated credential. |
| `--secret-years=N` | 1 | Client secret lifetime, 1 to 9 years. |
| `--tenant-id=GUID` | The signed-in tenant | Refuses to run if you are signed in to another tenant. |
| `--app-name=NAME` | `Straiker Ascend` | App registration display name. A re-run finds the app by this name. |
| `--client-id=GUID` | Found by name | Use this existing app registration. It must be single-tenant. |
| `--dry-run` | Off | Print every change and make none. Lookups still run, so the plan shows real IDs. |

Re-running is safe: it reuses the app, its service principal, the permission and the grant, and
updates the federated credential if Straiker's issuer or subject changed. With `--client-secret`
each run adds a new secret; the output says how to delete old ones.

## Values to paste into Straiker

In the Copilot Studio integration's **Set up Ascend** step:

| Console field | Value |
| --- | --- |
| Application (client) ID | `Application (client) ID:` line |
| Credential | *Federated credential*, or *Client secret* if you ran with `--client-secret` |
| Client secret | `Client secret:` line (client secret only; shown once) |

Save. Straiker signs in as the app and checks it holds `CopilotStudio.Copilots.Invoke`. A federated
credential can take a minute to reach Entra; if the check fails right after setup, retry it.

## Rotate or remove

- **Rotate a client secret:** re-run with `--client-secret`, paste the new secret in Straiker, then
  delete the old one: `az ad app credential list --id <client id>` and
  `az ad app credential delete --id <client id> --key-id <keyId>`.
- **Federated credential:** nothing to rotate.
- **Stop one agent:** stop sharing it with Straiker Ascend in Copilot Studio.
- **Remove everything:** *Disconnect* in the Set up Ascend step, then
  `az ad app delete --id <client id>`. Deleting the app removes its service principal, credential
  and permission grant. The Power Platform API service principal stays; other apps may use it.

## Related

- Straiker docs: https://docs.straiker.ai
- Microsoft: [Integrate an agent into an app with the Microsoft 365 Agents SDK](https://learn.microsoft.com/microsoft-copilot-studio/publication-integrate-web-or-native-app-m365-agents-sdk)
  (service-to-service application access).
