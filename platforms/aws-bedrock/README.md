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
| `straiker-agentcore-gateway.yaml` | `aws-bedrock-straiker-agentcore-gateway.yaml` | Straiker runtime guardrails for Amazon Bedrock AgentCore Gateway, offered by its own Straiker integration (see below) |

CloudFormation only creates stacks from templates in Amazon S3, so the console's link uses a copy
that Straiker hosts there. It is the same file as the release asset; compare them with
`SHA256SUMS` before you deploy.

## What this connects

| Product | What it does with this access |
| --- | --- |
| Discover | Inventories Bedrock agents, AgentCore runtimes and gateways, knowledge bases and action groups, and reads Bedrock invocation logs from the S3 buckets you name. |
| Ascend | Optional, with its own role (`straiker-bedrock-ascend.yaml`): sends red-team test prompts to the AgentCore runtimes you choose, or to every runtime in the account. The read-only role above never can. |
| Defend | Optional, with its own role (`straiker-bedrock-defend.yaml`): the kill switch denies a killed agent's invocations and model calls, and lifts both on restore. Runtime guardrails are separate; see the [Bedrock gateway integration guide](https://docs.straiker.ai/defend-ai/bedrock-gateway-integration). |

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
| AgentCore discovery | `bedrock-agentcore:ListAgentRuntimes`, `GetAgentRuntime`, `ListHarnesses`, `GetHarness`, `GetMemory`, `GetCodeInterpreter`, `GetBrowser`, `ListGateways`, `GetGateway`, `ListGatewayTargets`, `GetGatewayTarget`, `ListTagsForResource` | `*` |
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

**AgentCore Gateway guardrails** (`straiker-agentcore-gateway.yaml`): separate from the stacks above,
for the Straiker **Amazon Bedrock AgentCore Gateway** integration. It needs no Straiker role in your
account: it runs a Lambda function in your account that AgentCore Gateway calls as its REQUEST and
RESPONSE interceptor, and that sends each MCP tool call and model call to the Straiker Detect API with
the Straiker API key you paste into the stack. The key is a `NoEcho` parameter, stored in a new Secrets
Manager secret (or pass `ExistingSecretArn`). A model call in a format the function does not read is
stopped unless `AllowUnreadable` is `true`; a call to an agent on AgentCore Runtime behind the gateway
(its `/invocations` path) passes through unchecked. The template is over 51,200 bytes, so deploy it
from S3 (the console's quick-create link, or `aws cloudformation deploy --s3-bucket`). What it creates:

| Resource | What it can do |
| --- | --- |
| Interceptor Lambda function and its role | Write its own log group; read the Straiker key secret (and decrypt it through Secrets Manager when you pass an existing secret); `bedrock-agentcore:GetGateway` on gateways in this account and Region, to learn whether a calling gateway's inbound authorizer verified the caller's token (it names the user only for a `CUSTOM_JWT` gateway); in a VPC (`SubnetIds`), also the AWS managed policy `AWSLambdaVPCAccessExecutionRole`. It sends each tool call and model call to Straiker, with credentials in tool and server definitions (secret-named fields in any spelling, `headers` and `env` maps, URL credentials) redacted. It does not forward the caller's credentials; from the request headers it sends only the session id and the user name it derives from the verified token or the request signature |
| Lambda permission | `bedrock-agentcore.amazonaws.com` may invoke the function, from gateways in this account and Region |
| Statements in the interceptor function's resource policy (made by the attach function) | One per distinct service role of the gateways in `GatewayIdentifiers` (gateway ids, comma-separated without spaces; the template refuses anything else before creating a resource): `lambda:InvokeFunction` on the function, the role's ARN as the principal. Added before a gateway is attached, removed after it is detached. A gateway invokes its interceptor as its service role, and a grant on the role alone failed calls for 15 minutes or more on a gateway already serving calls |
| Managed policy `...InterceptorInvokePolicy...` | `lambda:InvokeFunction` on the interceptor only. Not attached by the stack; optional, for a gateway outside it, and not enough on its own (that gateway's role also needs a statement on the function). The first update from the earlier version detaches it from the named gateways' roles, where that version attached it |
| Attach function and its role (custom resources) | `bedrock-agentcore:GetGateway` on gateways in this account and Region; `UpdateGateway` and `iam:PassRole` (back to AgentCore only) on exactly the gateways you name and their service roles, which two lookup resources read first (one list each, so each answer fits CloudFormation's 4,096-byte response limit: up to 30 gateways per stack); on the interceptor function only, `lambda:GetPolicy`, `lambda:RemovePermission`, and `lambda:AddPermission` with one of those roles as the principal (a `lambda:Principal` condition); detach **only** the managed policy above from a role (an `iam:PolicyARN` condition), never attach one, and list where it is attached; read its own stack's status. Your gateways' roles are not changed |
| Log groups, alarms | 30-day logs; CloudWatch alarms when Straiker is unavailable or refuses the key, and when the interceptor fails |

Creating the stack adds the interceptor to each gateway you name and leaves any other interceptor
configuration as it is (a gateway already using its REQUEST or RESPONSE point is refused, unchanged);
deleting it removes exactly that, and the statements it added to the function. If a gateway cannot be detached on delete (AgentCore refuses the
update, or the gateway is still updating after ten minutes), the delete fails and names it, keeping
the stack and its function so that gateway is never left calling a deleted function; delete the
stack again once the gateway is ready. The full reference is the Straiker AgentCore Gateway integration guide.

## Prerequisites

- Permission to create IAM roles (or users), managed policies and CloudFormation stacks
  (`CAPABILITY_NAMED_IAM`) in the AWS account.
- The S3 bucket ARNs and prefixes where Bedrock writes invocation logs, if you want logs read.

## Run it

1. In the Straiker console's Amazon Bedrock onboarding, choose the **Authentication Method**, and
   enter your **S3 Bucket ARN** and **Prefix** values.
2. Open the CloudFormation link the console gives you. Check that the template's resources and
   policy match the tables above, then create the stack.

A dry run is the CloudFormation review page itself, or a change set: nothing is created until you
confirm.

To deploy from a release instead of the console's link, download and verify the template, then
create the stack with the parameter values the console shows:

```bash
VERSION=v0.1.0   # the latest release: https://github.com/straiker-ai/straiker-integrations/releases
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
- **Defend**: restore any killed agents in Straiker first, then delete the `straiker-bedrock-defend`
  stack to turn the kill switch off. The stack cannot be deleted while its deny policy is still attached
  to a role; detach it, and remove any `StraikerKillSwitch` statement left on a runtime yourself.

## Related

- Straiker docs: https://docs.straiker.ai, [Bedrock gateway integration](https://docs.straiker.ai/defend-ai/bedrock-gateway-integration)
- Network connectivity for private endpoints: [`straiker-broker`](https://github.com/straiker-ai/straiker-broker)
