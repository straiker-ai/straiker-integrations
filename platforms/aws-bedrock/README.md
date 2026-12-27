# AWS Bedrock

Straiker connects to Amazon Bedrock through CloudFormation templates. The Straiker console builds a
**quick-create** link with your values filled in; you review and deploy the stack in the AWS console,
then paste its output into Straiker.

The templates are in this folder and in every release, with checksums:

| Template | Release asset | What it is |
| --- | --- | --- |
| `straiker-bedrock-iam.yaml` | `aws-bedrock-straiker-bedrock-iam.yaml` | The read-only role (recommended) |
| `straiker-bedrock-iam-user.yaml` | `aws-bedrock-straiker-bedrock-iam-user.yaml` | The same policy on an IAM user with an access key |
| `straiker-bedrock-s3events.yaml` | `aws-bedrock-straiker-bedrock-s3events.yaml` | Optional: forwards new log objects to Straiker as they land |
| `straiker-bedrock-ascend.yaml` | `aws-bedrock-straiker-bedrock-ascend.yaml` | Optional: lets Ascend test the AgentCore agents you choose, or all of them |
| `straiker-bedrock-defend.yaml` | `aws-bedrock-straiker-bedrock-defend.yaml` | Optional: lets the Straiker kill switch stop and restart Bedrock agents |
| `straiker-agentcore-gateway.yaml` | `aws-bedrock-straiker-agentcore-gateway.yaml` | Optional: Straiker runtime guardrails for the AgentCore gateways you name |
| `straiker-agentcore-harness.yaml` | `aws-bedrock-straiker-agentcore-harness.yaml` | Optional: Straiker runtime guardrails for the AgentCore harness agents you name |

CloudFormation only creates stacks from templates in Amazon S3, so the console's link uses a copy
that Straiker hosts there. It is the same file as the release asset; compare them with
`SHA256SUMS` before you deploy.

## What this connects

| Product | What it does with this access |
| --- | --- |
| Discover | Inventories Bedrock agents, AgentCore runtimes and gateways, knowledge bases and action groups, and reads Bedrock invocation logs from the S3 buckets you name. |
| Ascend | Optional, with its own role (`straiker-bedrock-ascend.yaml`): sends red-team test prompts to the AgentCore runtimes you choose, or to every runtime in the account. The read-only role above never can. |
| Defend | Optional, with its own role (`straiker-bedrock-defend.yaml`): the kill switch denies a killed agent's invocations and model calls, and lifts both on restore. Runtime guardrails are separate stacks that run in your account: one for [AgentCore gateways](#agentcore-gateway-guardrails), one for [AgentCore harness agents](#agentcore-harness-guardrails). |

## What it creates in your account

The console offers two authentication methods. Both attach the same customer-managed policy.

| Method | Stack name | What it creates |
| --- | --- | --- |
| **IAM Role** (recommended) | `straiker-bedrock-scanner` | IAM role `straiker-bedrock-scanner` that only Straiker's cross-account role can assume, and only with the **External ID** shown in the console (`sts:AssumeRole` with an `sts:ExternalId` condition, plus `sts:TagSession`). No long-lived key. |
| **Access Key** | `straiker-bedrock-scanner` | IAM user `straiker-bedrock` and an access key, returned as stack outputs. The secret key stays readable to anyone who can describe the stack, so prefer the IAM Role method and rotate the key after onboarding. |

**Optional S3 events stack** (`straiker-bedrock-s3events.yaml`): an Amazon EventBridge connection
and API destination for Straiker's ingest webhook, an IAM role that lets EventBridge call only that
destination (`events:InvokeApiDestination`), and a rule that sends S3 object-created events for the
buckets you name. The webhook URL you pass as `WebhookURL` carries Straiker's ingest key, and the API
destination stores that URL as its endpoint, so anyone who can read your EventBridge configuration can
see it. Without this stack, Straiker reads the logs on a schedule instead.

Managed policy `<role or user name>Policy`, read-only:

| Statement | Actions | Resource |
| --- | --- | --- |
| Identity | `sts:GetCallerIdentity` | `*` |
| Bedrock discovery | `bedrock:ListAgents`, `GetAgent`, `ListAgentActionGroups`, `GetAgentActionGroup`, `ListAgentAliases`, `ListAgentVersions`, `ListAgentKnowledgeBases`, `GetKnowledgeBase`, `ListTagsForResource` | `*` |
| AgentCore discovery | `bedrock-agentcore:ListAgentRuntimes`, `GetAgentRuntime`, `ListAgentRuntimeEndpoints`, `ListHarnesses`, `GetHarness`, `GetMemory`, `GetCodeInterpreter`, `GetBrowser`, `ListGateways`, `GetGateway`, `ListGatewayTargets`, `GetGatewayTarget`, `ListTagsForResource` | `*` |
| Lambda | `lambda:GetFunctionConfiguration` (action-group functions) | `*` |
| CloudTrail | `cloudtrail:LookupEvents` | `*` |
| S3 buckets (only if you name buckets) | `s3:ListBucket`, `s3:GetBucketLocation` | The bucket ARNs you enter |
| S3 objects (only if you name buckets) | `s3:GetObject` | `<bucket ARN>/<prefix>*` for each bucket and prefix you enter |

It cannot invoke agents or models, change any resource, or read objects outside the prefixes you
enter.

**Optional Ascend role** (`straiker-bedrock-ascend.yaml`, stack `straiker-bedrock-ascend`): a separate
IAM role `straiker-bedrock-ascend` with its own **External ID**, assumable only by Straiker's
cross-account role with that ID. Its only permissions:

| Statement | Actions | Resource |
| --- | --- | --- |
| Identity | `sts:GetCallerIdentity` | `*` |
| Invoke chosen runtimes | `bedrock-agentcore:InvokeAgentRuntime` | Each runtime ARN you list in `RuntimeArns`, or, left empty, every AgentCore runtime in the account (including ones created later) |
| Invoke their endpoints | `bedrock-agentcore:InvokeAgentRuntime` | `<runtime ARN>/runtime-endpoint/*` for each, or every runtime's endpoints (AgentCore checks both) |

Each test prompt is a real invocation of your agent, billed to your account, and the agent's own tools
run as they would for a user. The Straiker console does not offer this role yet; until it does, you
can deploy it from a release with the External ID and runtime ARNs Straiker gives you.

**Optional Defend role** (`straiker-bedrock-defend.yaml`, stack `straiker-bedrock-defend`): a separate
IAM role `straiker-bedrock-defend` with its own **External ID**, assumable only by Straiker's
cross-account role with that ID, and a managed policy `straiker-bedrock-defend-deny-models` that denies
`bedrock:InvokeModel` and `bedrock:InvokeModelWithResponseStream` (which also cover Converse). The role's
only permissions:

| Statement | Actions | Resource |
| --- | --- | --- |
| Identity | `sts:GetCallerIdentity` | `*` |
| Runtime resource policies | `bedrock-agentcore:GetResourcePolicy`, `PutResourcePolicy`, `DeleteResourcePolicy` | Every AgentCore runtime in the account, or the runtime ARNs you list in `RuntimeArns` |
| Deny model calls on agent roles | `iam:AttachRolePolicy`, `iam:DetachRolePolicy` | Roles in the account, **only** for the `-deny-models` policy above (an `iam:PolicyARN` condition), so it can never attach a policy that grants anything |

When you kill an agent in Straiker:

- **AgentCore runtime** invoked directly: Straiker adds one statement, Sid `StraikerKillSwitch`, to the
  runtime's resource policy. It denies `bedrock-agentcore:InvokeAgentRuntime` to every principal, your own
  administrators included, so AWS refuses new invocations within seconds.
- **Every IAM role the agent runs as** (the runtime's or harness's execution role, a classic agent's
  service role): Straiker attaches the `-deny-models` policy, so the agent can no longer call a Bedrock
  model, including in runs already in progress. Callers see the agent fail rather than a clean refusal.
  A role that another Straiker-discovered agent also uses is left alone, because the deny would stop that
  agent too; if that leaves nothing to act on, the kill is recorded in Straiker but not enforced on AWS,
  and the Straiker console says so on the agent.

Restoring the agent removes exactly what the kill added: your own resource-policy statements stay as they
were, a policy that held nothing else is deleted, and the deny policy is detached. Each kill and restore
is in Straiker's audit log, and the role's calls are in your CloudTrail under the session name
`straiker-kill-switch`.

What it does not cover: an agent that calls models outside Amazon Bedrock keeps reaching them (an
AgentCore runtime is still stopped by its resource policy).

### Runtime guardrails

Two optional stacks have Straiker check AgentCore traffic while your agents run. They are separate from
the stacks above and need no Straiker role in your account: each runs Lambda functions in your account
that send what they check to the Straiker Detect API, with the live-check key you paste into the
stack. The key is a `NoEcho` parameter, stored in a new Secrets Manager secret (or pass
`ExistingSecretArn`).

| Stack | Use it for | What it checks | What it can block |
| --- | --- | --- | --- |
| `straiker-agentcore-gateway.yaml` | Apps and agents that call tools or models through AgentCore Gateway | Each MCP tool call and its result, each model call and its answer | All four |
| `straiker-agentcore-harness.yaml` | AgentCore harness agents (created with `CreateHarness`) | The caller's messages, each tool call and its result, and the agent's final answer | All but the final answer |

A harness that calls tools through a protected gateway can have both: the tool call is then checked by
each. Agents you deploy on AgentCore Runtime from your own code have no lifecycle hooks, so the harness
stack does not apply to them.

- **Your Straiker policy decides what is stopped.** The table says what each stack can block. With the
  default policy, calls to known malicious addresses are blocked, and most other checks, prompt injection
  and harmful content included, only record what they find until you set them to block.
- **US production only for now.** Both stacks send to `https://api.prod.straiker.ai/api/v3/detect` unless
  you change `StraikerDetectUrl`. A key from another Straiker environment is refused there, and a refused
  key stops every call.
- **Region**: create each stack in the Region of the gateways or harnesses it names. Name each one in
  one stack only.
- **Size**: both templates are over 51,200 bytes, so deploy them from S3 (the console's quick-create
  link, or `aws cloudformation deploy --s3-bucket`).
- **If Straiker is unavailable**, calls are stopped unless you set `FailOpen` to `true`.

#### AgentCore Gateway guardrails

`straiker-agentcore-gateway.yaml` runs a function that AgentCore Gateway calls as its REQUEST and
RESPONSE interceptor. A model call in a format the function does not read is stopped unless
`AllowUnreadable` is `true`; a call to an agent on AgentCore Runtime behind the gateway (its
`/invocations` path) passes through unchecked. What it creates:

| Resource | What it can do |
| --- | --- |
| Interceptor Lambda function and its role | Write its own log group; read the Straiker key secret (and decrypt it through Secrets Manager when you pass an existing secret); `bedrock-agentcore:GetGateway` on gateways in this account and Region, to learn whether a calling gateway's inbound authorizer verified the caller's token (it names the user only for a `CUSTOM_JWT` gateway); in a VPC (`SubnetIds`), also the AWS managed policy `AWSLambdaVPCAccessExecutionRole`. It sends each tool call and model call to Straiker, with credentials in tool and server definitions (secret-named fields in any spelling, `headers` and `env` maps, URL credentials) redacted. It does not forward the caller's credentials. It names the gateway by its AWS ID and its name (or `ApplicationName`). From the request headers it sends only the session id, the user name it derives from the verified token or the request signature and, when an AgentCore harness makes the call, that harness's session id and trace id |
| Lambda permission | `bedrock-agentcore.amazonaws.com` may invoke the function, from gateways in this account and Region |
| Statements in the interceptor function's resource policy (made by the attach function) | One per distinct service role of the gateways in `GatewayIdentifiers` (gateway ids, comma-separated without spaces; the template refuses anything else before creating a resource): `lambda:InvokeFunction` on the function, the role's ARN as the principal. Added before a gateway is attached, removed after it is detached. A gateway invokes its interceptor as its service role, and a grant on the role alone failed calls for 15 minutes or more on a gateway already serving calls |
| Attach function and its role (custom resources) | `bedrock-agentcore:GetGateway` on gateways in this account and Region; `UpdateGateway` and `iam:PassRole` (back to AgentCore only) on exactly the gateways you name and their service roles, which two lookup resources read first (one list each, so each answer fits CloudFormation's 4,096-byte response limit: up to 30 gateways per stack); on the interceptor function only, `lambda:GetPolicy`, `lambda:RemovePermission`, and `lambda:AddPermission` with one of those roles as the principal (a `lambda:Principal` condition); read its own stack's status. No permission to change any IAM role or policy: your gateways' roles are not changed |
| Log groups, alarms | 30-day logs; CloudWatch alarms when Straiker is unavailable or refuses the key, and when the interceptor fails |

Creating the stack adds the interceptor to each gateway you name and leaves any other interceptor
configuration as it is (a gateway already using its REQUEST or RESPONSE point is refused, unchanged);
deleting it removes exactly that, and the statements it added to the function. If a gateway cannot be detached on delete (AgentCore refuses the
update, or the gateway is still updating after ten minutes), the delete fails and names it, keeping
the stack and its function so that gateway is never left calling a deleted function; delete the
stack again once the gateway is ready. More detail is in the
[AgentCore Gateway guide](https://docs.straiker.ai/defend-ai/agentcore-gateway-integration).

#### AgentCore harness guardrails

`straiker-agentcore-harness.yaml` registers a function as lifecycle hooks on each harness you name, and
keeps the hooks a harness already has. A blocked request never starts, a blocked tool call never runs,
and a blocked tool result stops the agent before it acts on it. What it creates:

| Resource | What it can do |
| --- | --- |
| Hook Lambda function and its role | Write its own log group; read the Straiker key secret (and decrypt it through Secrets Manager when you pass an existing secret); in a VPC (`SubnetIds`), also the AWS managed policy `AWSLambdaVPCAccessExecutionRole`. For each event it sends the caller's messages, the tool call, or the tool call with its result, and the harness's name (or `ApplicationName`), AWS ID, session id and trace id. It sends no AWS credentials, no other request header and no user name (AgentCore gives hooks none) |
| Final-answer Lambda function and its role (`FinalAnswerMonitor`, on by default) | Write its own log group and read the same secret; in a VPC, the same managed policy. CloudWatch Logs gives it the agent's own telemetry records from each named harness's runtime log group, and it sends Straiker the final answer in them, with the harness's name, AWS ID, session id and trace id. `logs.amazonaws.com` may invoke it, from AgentCore runtime log groups in this account and Region |
| Attach function and its role (custom resources) | `bedrock-agentcore:GetHarness` on harnesses in this account and Region; on exactly the harnesses you name, which lookup resources read first: `UpdateHarness`, `GetAgentRuntime` and `UpdateAgentRuntime` on their runtimes and `GetMemory` and `UpdateMemory` on their memories (AWS checks both when a harness is updated), `iam:PassRole` on their execution roles (back to AgentCore only), and `logs:PutSubscriptionFilter` and `logs:DeleteSubscriptionFilter` on their runtime log groups; on the hook function only, `lambda:AddPermission` and `lambda:RemovePermission`. No permission to change any IAM role or policy: your harnesses' roles are not changed |
| On each harness you name | Up to four lifecycle hooks (`beforeInvocation`, `beforeToolCall`, `afterToolCall`, `afterInvocation`) and, for the final answer, one subscription filter named `straiker-final-answer-<harness ID>` on its runtime log group |
| Statements in the hook function's resource policy (made by the attach function) | One per distinct execution role of those harnesses: `lambda:InvokeFunction` on the function, the role's ARN as the principal |
| Log groups, alarms | 30-day logs (`LogRetentionInDays`); CloudWatch alarms when Straiker is unavailable or refuses the key, when the hook function fails or is throttled, and when Straiker flags a final answer |

A harness can have at most 20 hooks. Ten harnesses with the longest names fit in one stack, and more
with shorter names; past the limit the stack fails before it changes any harness and says how many fit.
Each harness takes about four minutes to update, because AgentCore redeploys it.

What it does not cover:

- **The agent's final answer cannot be blocked.** AgentCore gives hooks no model output, so the answer is
  read from the harness's logs after the user has received it: Straiker can alert on it, not stop it. This
  relies on what AgentCore logs today, not on a documented contract. The stack's `MonitoredHarnessIds` and
  `UnmonitoredHarnessIds` outputs say which harnesses it reads answers from. CloudWatch Logs allows five
  subscription filters on a log group and this uses one, so a harness whose log group is full is listed in
  `UnmonitoredHarnessIds`. Its hooks still work.
- **AgentCore passes a hook at most 64 KiB.** A request whose messages were cut to that size is stopped
  (`TruncatedPrompt`, `deny` by default). Of a longer tool call or result, only the part that arrives is
  checked (`Truncated`, `check` by default; `deny` stops it instead).
- **A caller can override the harness's settings for one call.** `InvokeHarness` accepts a system prompt,
  tools and a model of the caller's own, and AgentCore passes hooks only the messages. Allow
  `bedrock-agentcore:InvokeHarness` only for the application that builds the requests, not for end users.
- **Commands run directly in a harness's session skip the hooks.** Deny
  `bedrock-agentcore:InvokeAgentRuntimeCommand` and `bedrock-agentcore:InvokeAgentRuntimeCommandShell` to
  everyone but administrators, on the harness and on its runtime.

Code that manages a harness must list the Straiker hooks too: `UpdateHarness` replaces the whole hook
list, so a deploy that leaves them out removes them.

Deleting the stack removes its hooks, filters and statements and leaves the harnesses' other hooks. If a
harness cannot be updated within ten minutes, the delete fails and names it, keeping the stack and its
function so that harness never calls a deleted function; delete the stack again once it is `READY`.

## Prerequisites

- Permission to create IAM roles (or users), managed policies and CloudFormation stacks
  (`CAPABILITY_NAMED_IAM`) in the AWS account.
- The S3 bucket ARNs and prefixes where Bedrock writes invocation logs, if you want logs read.
- For a runtime guardrails stack: permission to create IAM resources and Lambda functions, the gateway or
  harness IDs (the last part of each ARN), and the live-check key, which the Straiker console shows when
  you choose **Protect** on your Amazon Bedrock connection. If your console has no **Protection** tab, use
  the key of a **Custom Gateway** integration. A wrong key is refused, and then every call is stopped.

## Run it

1. In the Straiker console's Amazon Bedrock onboarding, choose the **Authentication Method**, and
   enter your **S3 Bucket ARN** and **Prefix** values.
2. Open the CloudFormation link the console gives you. Check that the template's resources and
   policy match the tables above, then create the stack.
3. For runtime guardrails, create the gateway or harness stack with the IDs to protect and your
   live-check key.

A dry run is the CloudFormation review page itself, or a change set: nothing is created until you
confirm.

To deploy from a release instead of the console's link, download and verify the template, then
create the stack with the parameter values the console shows:

```bash
VERSION=v0.1.9   # the latest release: https://github.com/straiker-ai/straiker-integrations/releases
BASE=https://github.com/straiker-ai/straiker-integrations/releases/download/$VERSION
curl -fsSLO "$BASE/aws-bedrock-straiker-bedrock-iam.yaml"
curl -fsSLO "$BASE/SHA256SUMS"
grep ' aws-bedrock-straiker-bedrock-iam.yaml$' SHA256SUMS | shasum -a 256 -c -

aws cloudformation create-stack --stack-name straiker-bedrock-scanner \
  --template-body file://aws-bedrock-straiker-bedrock-iam.yaml --capabilities CAPABILITY_NAMED_IAM \
  --parameters ParameterKey=ExternalId,ParameterValue=<External ID> \
    ParameterKey=StraikerAssumerRoleArn,ParameterValue=<Straiker role ARN> \
    ParameterKey=BucketArns,ParameterValue='<bucket ARN>' \
    ParameterKey=ObjectArns,ParameterValue='<bucket ARN>/<prefix>*'
```

## Values to paste into Straiker

| Console field | Value |
| --- | --- |
| Role ARN | Stack output `RoleArn` (IAM Role method) |
| Access Key ID | Stack output `AccessKeyId` (Access Key method) |
| Secret Access Key | Stack output `SecretAccessKey` (Access Key method) |
| Regions to Scan | The regions where your Bedrock agents run |

The **External ID** is generated by the console and already filled into the stack; keep it as is.

## Rotate or remove

- **Bucket changes**: when you add buckets or prefixes in Straiker, update the stack with the new
  `BucketArns` and `ObjectArns` parameter values the console shows; Straiker reads only what the
  stack grants.
- **Rotate** (Access Key method): create a new access key for the user, update Straiker, delete the
  old key. The IAM Role method has no long-lived secret.
- **Remove**: delete the CloudFormation stack; it removes the role or user and the policy. Remove
  the integration in the Straiker console too.
- **Ascend**: change the runtimes by updating the `straiker-bedrock-ascend` stack's `RuntimeArns` (empty: all);
  delete that stack to stop Ascend without affecting Discover.
- **Newer permissions**: a stack from an earlier release keeps the permissions it was created with. Update
  it with the current template to add new ones, such as `ListAgentRuntimeEndpoints`.
- **Runtime guardrails**: change what is protected by updating the stack's `GatewayIdentifiers` or
  `HarnessIdentifiers`; delete the stack to stop checking. To rotate the key, update `StraikerApiKey` (or
  your own secret); the functions read the new key within five minutes, so revoke the old one after that.
- **Updating a gateway stack from v0.1.8**: each gateway becomes a new agent in Straiker, once, because
  Straiker now tells gateways apart by their AWS ID and not by their name. Earlier activity stays under
  the old agent. Point any Straiker policy that names the old agent at the new one.
- **Defend**: restore any killed agents in Straiker first, then delete the `straiker-bedrock-defend`
  stack to turn the kill switch off. The stack cannot be deleted while its deny policy is still attached
  to a role; detach it, and remove any `StraikerKillSwitch` statement left on a runtime yourself.

## Related

- Straiker docs: https://docs.straiker.ai, [AgentCore Gateway guardrails](https://docs.straiker.ai/defend-ai/agentcore-gateway-integration)
- Network connectivity for private endpoints: [`straiker-broker`](https://github.com/straiker-ai/straiker-broker)
