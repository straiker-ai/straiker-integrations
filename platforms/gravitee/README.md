# Gravitee APIM

`straiker` is a policy plugin for Gravitee API Management 4.x. Installed on your gateway and
Management API and added to an API's request and response phases, it checks every model call
through that API with Straiker Defend AI before the model sees it, and the model's answer before
your client sees it. A blocked call gets a normal assistant reply that explains the block, in the
client's own format (Anthropic, OpenAI, OpenAI Responses, Amazon Bedrock, Gemini or Vertex AI,
JSON or stream).

Unlike the other platforms here, this is not a setup script: it runs inside your gateway on every
model call. It is published here as a release asset, with a checksum:

| Release asset | SHA-256 | What it is |
| --- | --- | --- |
| `gravitee-policy-straiker-0.2.0.zip` | `6be18a14f546d7b39375e8c62a70e222b626fb10dd0bb8b02d12d1dac3170faa` | The plugin, version 0.2.0 |

Tested on Gravitee APIM **4.14.11** Community Edition (official Docker images, no license), with
v4 HTTP proxy APIs. It is built for the Gravitee APIM 4.x policy API.

## What this connects

| Product | What it does with this access |
| --- | --- |
| Discover | Each coding agent and application calling through the gateway appears as an agent, with its users and sessions. |
| Ascend | Not used |
| Defend | Checks each prompt, tool result and answer with your Straiker controls, and blocks what they block, at the gateway. |

## What it creates in your account

Nothing in a cloud account. The plugin changes only what you install and configure in Gravitee:

| Item | Where | Why |
| --- | --- | --- |
| The `straiker` policy plugin (the zip) | The plugin directory of every gateway node and the Management API | The gateway runs the policy; the Management API shows it in Policy Studio |
| The **Straiker** policy on an API's request and response phases | The APIs you choose, in Policy Studio | Checks that API's model calls |
| Your Straiker key, as an encrypted API property (recommended) | The API's properties | The policy's credential for Straiker |

At runtime the policy sends each model call's body (the conversation, the user from the token
your plan verified, and a session id) to `https://api.prod.straiker.ai/api/v3/detect`, and then
the model's answer. To identify the caller it reads the request's `User-Agent`, `originator` and
session headers, the shape of the body, and the verified token's claims. It redacts credentials found in tool definitions before sending,
and the model still receives the request unchanged. It sends nothing else and opens no other
connection.

## Prerequisites

- Gravitee APIM 4.x, self-hosted: a gateway and a Management API you can add plugins to and
  restart.
- A **Custom Gateway** integration in the Straiker console (**Defend** > **Add Agent** > **Custom
  Gateway**), and its key (`sk_agt_...`).
- The gateway can reach `api.prod.straiker.ai` on port 443.

## Run it

Download the pinned release asset and verify its checksum. Never use a copy from `main`.

```bash
VERSION=<release>   # a release that lists gravitee-policy-straiker-0.2.0.zip: https://github.com/straiker-ai/straiker-integrations/releases
BASE=https://github.com/straiker-ai/straiker-integrations/releases/download/$VERSION
curl -fsSLO "$BASE/gravitee-policy-straiker-0.2.0.zip"
curl -fsSLO "$BASE/SHA256SUMS"
grep ' gravitee-policy-straiker-0.2.0.zip$' SHA256SUMS | shasum -a 256 -c -
```

Copy the zip, unchanged, into the plugin directory of every gateway node and of the Management API
(`/opt/graviteeio-gateway/plugins` and `/opt/graviteeio-management-api/plugins` in the official
images; with Docker or Helm, a second plugin directory per service), and restart both. Then, in
Policy Studio, add the **Straiker** policy to the API's request and response phases and set its
key. The [Gravitee guide](https://docs.straiker.ai/defend-ai/gravitee-integration) covers the
Docker and Helm installs, the settings, the JWT plan that identifies users, Claude Code on Amazon
Bedrock, verification and limitations.

## Values to paste into Straiker

None. The value goes the other way: paste the Custom Gateway key from the Straiker console into the
policy's **Straiker key** setting in Gravitee, or into the encrypted API property it reads.

## Rotate or remove

- Rotate: put the new key from the Straiker console in the API property (or the policy setting) and
  redeploy the API. The policy reads the key on every call, so nothing else changes.
- Remove: delete the **Straiker** policy from the API's flows and redeploy. To uninstall the
  plugin, remove the zip from the gateway and Management API plugin directories and restart both.

## Related

- Straiker docs: https://docs.straiker.ai/defend-ai/gravitee-integration
- Custom Gateway contract the policy implements: https://docs.straiker.ai/defend-ai/custom-gateway-integration
