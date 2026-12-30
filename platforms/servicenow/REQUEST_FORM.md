# Connect ServiceNow to Straiker: request form

Fill this in before the onboarding session. It covers the decisions to make and the details to have ready.
The Straiker console walks you through the rest, with the exact command to run:
**Add Agent Platform > ServiceNow**.

> **Do not put secrets in this form or in email.** Client secrets, passwords and the Virtual Agent API token
> are pasted only into the Straiker console, by your admin, during the session.

---

## 1. What you want Straiker to do

Discover is always on. You can turn Ascend and Defend monitoring on later.

| Product | What it does | Your choice |
|---|---|---|
| **Discover** | Lists the instance's Virtual Agent and published topics, Now Assist skills, generative AI models, and AI Agent Studio agents where installed. Reads configuration only, never conversations, and cannot change anything. | Always on |
| **Ascend** | Red-team tests the Virtual Agent through the Virtual Agent API, as a test user with no roles. Topics run for real: a topic that opens a ticket opens a real one. Classic topics only for now. | ☐ Yes ☐ No |
| **Defend monitoring** | Reads the Virtual Agent's conversations every 15 minutes, after they happen, and scores each turn. Reports what it finds; cannot block a reply. Its read-only user holds `interaction_admin` to read message text, or a custom role with read ACLs your security administrator adds. | ☐ Yes ☐ No |
| **Defend guardrail** | Checks AI agent and Now Assist prompts and responses through AI Guardian, which can block them. Replaces the instance's current guardrail provider. | ☐ Yes ☐ No |

---

## 2. Who needs to be in the session

| Role | Needed for | Name and email |
|---|---|---|
| ServiceNow admin (the `admin` role, with a local password) | Running the setup script (all products) | |
| Whoever owns instance-wide OAuth settings | Allowing the OAuth client-credentials grant (see section 4) | |
| Virtual Agent owner | Ascend: confirming the Bot to Bot channel and the Virtual Agent API are not used by another integration, and which topics have side effects | |
| Security administrator (optional) | Discover: the read ACL for published topics, if Straiker reports that table as denied. Defend: the custom role and read ACLs, if you choose least privilege over `interaction_admin` | |
| AI Guardian owner (`sn_nowassist_admin.nsa_admin`) | Defend guardrail: making Straiker the active guardrail provider | |
| Straiker console admin | Entering the details and connecting | |

---

## 3. Details to have ready

| Detail | Example | Where to find it | Needed for |
|---|---|---|---|
| Instance URL | `https://<instance>.service-now.com` | Your browser's address bar | All |
| Sign-in method | OAuth client credentials (recommended) or password | Your decision; see section 4 | All |
| Ascend user's email | `straiker-ascend@<your domain>` | Any address no other ServiceNow user has; it never receives mail | Ascend |
| Instance type | Production, sub-production or test | | Ascend: we recommend a sub-production instance |

---

## 4. Before the session

| Check | Done |
|---|---|
| The admin can run `bash`, `curl` and `jq` on a machine that reaches the instance | ☐ |
| The admin will run setup in the Global application with the Default update set (setup's records are specific to this instance and must not be promoted) | ☐ |
| For OAuth: you have decided whether to set `glide.oauth.inbound.client.credential.grant_type.enabled` to true. It is instance-wide; the setup script sets it only when asked (`--enable-client-credentials`). Otherwise choose password sign-in. | ☐ |
| If the instance restricts inbound IP addresses, it allows Straiker's addresses (your Straiker contact sends them) | ☐ |
| For the Defend guardrail: AI Admin Hub shows **Guardrail service providers** under AI Guardian (Zurich or later, with a Now Assist or ServiceNow Otto application) | ☐ |
| For Ascend: the **Virtual Agent API** (`sn_va_as_service`) is installed from the ServiceNow Store | ☐ |
| For Ascend: no other integration uses the Virtual Agent API's Bot to Bot channel (setup refuses otherwise) | ☐ |
| For Ascend: you have reviewed which Virtual Agent topics create records, and accept that test runs may create them | ☐ |

---

## 5. What Straiker can and can't do with what you create

| Credential | Can | Can't |
|---|---|---|
| Discover user (`straiker_discover`, web-service only, `snc_read_only`) | Read Virtual Agent topics, Now Assist skills and models, AI Agent Studio agents, and which plugins are installed | Change any record, sign in to the UI, read conversations, or chat with the Virtual Agent |
| Ascend user (`straiker_ascend`, web-service only, no roles) and the Virtual Agent API token | Chat with the Virtual Agent as that user, and read what any ordinary signed-in user may read (limit the Ascend OAuth application to `/api/sn_va_as_service` with a REST API Auth Scope to stop even that) | Chat as any other user (two business rules prevent it), change configuration, or sign in to the UI |
| Defend monitoring user (`straiker_monitor`, web-service only, `snc_read_only` + `interaction_admin` or the custom read role) | Read Virtual Agent conversations and their messages; with `interaction_admin`, every interaction on the instance | Change any record, chat with the Virtual Agent, or sign in to the UI |

Questions: your Straiker contact.
