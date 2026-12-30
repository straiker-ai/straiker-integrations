# straiker-integrations

Setup assets for connecting your cloud and AI platforms to [Straiker](https://www.straiker.ai): the
scripts and templates you run in your own account to grant Straiker access, and a reference of
exactly what each one grants.

The setup scripts and role templates run with your credentials, take your tenant values as
arguments, print the values to paste into the Straiker console, and send nothing to Straiker. The
exceptions are `straiker-agentcore-gateway.yaml` and `straiker-agentcore-harness.yaml`
([AWS Bedrock](platforms/aws-bedrock/README.md)): they install functions in your account that send your
AgentCore gateways' tool calls and model calls, and your AgentCore harness agents' messages, tool calls
and final answers, to Straiker to be checked. Download every asset from a
[release](https://github.com/straiker-ai/straiker-integrations/releases) and check it against the
release's `SHA256SUMS`; do not run copies from `main`.

## Platforms

| Platform | Setup asset | Access granted | Docs |
| --- | --- | --- | --- |
| [Databricks](platforms/databricks/) | `setup.sh`, `teardown.sh` | Discover: a workspace-admin service principal whose secret is pinned to read-only scopes. Ascend (optional): a principal that may prompt chosen Genie spaces and read their tables. | [README](platforms/databricks/README.md) |
| [Microsoft Copilot Studio](platforms/copilot-studio/) | `setup.sh` | Ascend only (Discover and Defend use admin consent in the console): a single-tenant app registration with the Power Platform API application permission `CopilotStudio.Copilots.Invoke`, and a federated credential trusting Straiker (no secret) or a client secret. It reaches only agents you set to No authentication and share with it. | [README](platforms/copilot-studio/README.md) |
| [Azure AI Foundry](platforms/azure-ai-foundry/) | `setup.sh`, `setup.ps1` | Entra service principal with Reader, Monitoring Reader and Foundry User on chosen subscriptions and projects. | [README](platforms/azure-ai-foundry/README.md) |
| [Google Cloud](platforms/google-cloud/) | `setup.sh`, `setup-model-logs.sh` | Service account (keyless WIF by default) with Vertex AI and Trace read plus read on the telemetry bucket, or BigQuery read for model logs. Ascend (optional): a separate service account that may query every Agent Engine in the project, or only the ones you name. | [README](platforms/google-cloud/README.md) |
| [Snowflake](platforms/snowflake/) | `setup.sh`, `teardown.sh` | Discover: a key-pair service user with `MONITOR` on the agents in chosen databases and read-only metadata access to their tools, and no warehouse. Defend (optional): a user that reads Cortex Agent traces, by default on a dedicated X-Small warehouse with a monthly credit cap. Ascend (optional): a user that may prompt chosen Cortex Agents with a typical user's rights, and use the warehouses their tools run on. | [README](platforms/snowflake/README.md) |
| [ServiceNow](platforms/servicenow/) | `setup.sh`, `teardown.sh`, `setup-guardrail.sh` | Discover: a web-service-only user with `snc_read_only` and read roles for Now Assist and AI Agent Studio, signing in with its own OAuth client-credentials application (or a password). Ascend (optional): a web-service-only user with no roles that chats with the Virtual Agent through the Virtual Agent API, with a message-auth token and two business rules that stop the token from chatting as anyone else. Defend monitoring (optional): a web-service-only user with `snc_read_only` and `interaction_admin` (or a custom read role) that reads Virtual Agent conversations after they happen. Defend guardrail (optional): Straiker as AI Guardian's custom guardrail, so AI Guardian can block AI agent and Now Assist prompts and responses. | [README](platforms/servicenow/README.md) |
| [AWS Bedrock](platforms/aws-bedrock/) | CloudFormation templates (`straiker-bedrock-iam.yaml`, `straiker-bedrock-iam-user.yaml`, `straiker-bedrock-s3events.yaml`, `straiker-bedrock-ascend.yaml`, `straiker-bedrock-defend.yaml`, `straiker-agentcore-gateway.yaml`, `straiker-agentcore-harness.yaml`) | IAM role assumable by Straiker with an External ID, read-only on Bedrock and AgentCore, and read on the log buckets you name. Ascend (optional): a separate role that may invoke only the AgentCore runtimes you choose, or every runtime in the account. Defend (optional): a separate role the kill switch uses to deny a killed agent's invocations and Bedrock model calls. Runtime guardrails (optional): functions in your account that check the AgentCore gateways and harness agents you name; Straiker gets no role for them. | [README](platforms/aws-bedrock/README.md) |
| [AWS log ingest](platforms/aws-log-ingest/) | CloudFormation template (`straiker-log-ingest-s3-reader.yaml`) | IAM role assumable by Straiker with an External ID that reads only the S3 buckets and prefixes you name. | [README](platforms/aws-log-ingest/README.md) |

Straiker product documentation: https://docs.straiker.ai

## Runtime integrations

Integrations that run alongside your AI apps live in their own repositories:

| Repository | What it is |
| --- | --- |
| [`straiker-databricks-guardrail`](https://github.com/straiker-ai/straiker-databricks-guardrail) | Straiker guardrail for Databricks Unity Gateway, deployed as a Databricks App |
| [`apim`](https://github.com/straiker-ai/apim) | Straiker guardrails for Azure API Management |
| [`kong`](https://github.com/straiker-ai/kong) | Straiker plugin for Kong Gateway |
| [`straiker-broker`](https://github.com/straiker-ai/straiker-broker) | Broker that connects Straiker into private customer networks |
| [`ascend-tunnel`](https://github.com/straiker-ai/ascend-tunnel) | Tunnel agent for Ascend |
| [`onprem-installer`](https://github.com/straiker-ai/onprem-installer) | Tools and charts for on-premises installs |
| [`homebrew-tap`](https://github.com/straiker-ai/homebrew-tap) | Homebrew tap for Straiker tools |

## Contributing and security

- Adding or changing a platform: [CONTRIBUTING.md](CONTRIBUTING.md).
- Reporting a vulnerability: [SECURITY.md](SECURITY.md).

Licensed under the [Apache License 2.0](LICENSE).
