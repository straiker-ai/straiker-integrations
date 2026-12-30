# Contributing

## Scope

This repository holds **setup assets and the catalog only**:

- Scripts and templates a customer runs in their own account to grant Straiker access.
- The per-platform reference of exactly what each asset grants.

Runtime integrations (gateways, plugins, guardrails, agents, installers) live in their own
repositories and are only linked from the [catalog](README.md#runtime-integrations):
`straiker-databricks-guardrail`, `apim`, `kong`, `straiker-broker`, `ascend-tunnel`,
`onprem-installer`, `homebrew-tap`. Do not copy their code here.

One exception: a built runtime template may be published here when its source lives in its own
repository, where its code, tests and changes are reviewed:

- `platforms/aws-bedrock/straiker-agentcore-gateway.yaml` is built from `gateways/agentcore` in
  `straiker-ai/artifacts`.
- `platforms/aws-bedrock/straiker-agentcore-harness.yaml` is built from `harness-hook` in
  `straiker-ai/straiker-agentcore-guardrails` (`cloudformation/straiker-harness-hook.yaml` there).
- `platforms/servicenow/guardrail/*.js` are the AI Guardian transformer scripts from
  `servicenow/guardian` in `straiker-ai/straiker-servicenow-platform`.

Only the built template is published here, byte-identical to the source build and listed in the
release's `SHA256SUMS`. It is never edited here, and none of its code is copied into another file of
this repository.

This repository is public. Never commit a secret, token, tenant or account ID, internal hostname,
internal bucket URL or customer data, including in examples and test fixtures. Use placeholders
such as `<12 digits>` or `https://dbc-1a2b3c4d-5e6f.cloud.databricks.com`.

## Rules for setup assets

Every script or template must:

1. **Stay generic.** Tenant values (account IDs, external IDs, workspace URLs) are arguments or
   parameters, never constants.
2. **Never contact Straiker.** It changes the customer's account and prints the values to paste
   into the console; the customer pastes them. The exception is a built runtime template published
   under the scope exception above: what `straiker-agentcore-gateway.yaml` and
   `straiker-agentcore-harness.yaml` install, and the AI Guardian guardrail `setup-guardrail.sh`
   installs, send the traffic they protect to Straiker to be checked, and their platform README says exactly what is sent.
3. **Print the values to paste**, named as the console names its fields, in the console's order.
4. **Support `--help`, and `--dry-run` when it changes anything.** A dry run prints every change
   and makes none (read-only lookups are fine so the plan shows real IDs). It never shows a secret.
5. **Be idempotent.** Re-running reuses what exists. When a re-run mints a new credential, it says
   how to retire the old one.
6. **Never write secrets to disk.** Hold them in memory and print them once. Where a platform's
   credential must be a file (for example a GCP key), create it in a private `mktemp` directory
   with mode 0600 and tell the customer to delete it.
7. **Pass linting:** `shellcheck` for `*.sh` (clean at the default level for new scripts; CI fails
   on warnings and errors), `PSScriptAnalyzer` for `*.ps1` (CI fails on errors). Bash scripts use
   `set -euo pipefail` and should run on bash 3.2 (the macOS default).
8. **Survive a failure at any step.** A run that stops partway and is then re-run, as its error
   message says, must finish correctly. Order the steps for it: never delete a record that holds a
   value you restore later (an original setting, say) before you restore it.
9. **Never adopt what it did not create.** Reuse an existing user, role or application only when it
   has exactly the shape the script creates (name, type, roles); otherwise stop and say why, before
   the first change. Teardown removes only records with the script's marker or shape, and lists any
   it finds but leaves.
10. **Fail closed.** Where a safeguard was verified only on certain product versions, refuse other
    versions unless the admin passes an explicit flag, and document the check to run after. Where an
    identity must hold nothing more than it is given, check its effective permissions (inherited
    through groups or roles too), not only direct grants. A re-run that leaves out a flag must never
    grant more than the first run did. A guard that matches request paths normalises them first
    (decoding, case, repeated slashes, `.` and `..` segments).
11. **Claim only what was run.** The README separates what was verified against a real account from
    what ran only against a fake, or not at all. A platform with `tests/<platform>/run.sh` keeps it
    passing; CI runs it, and it should fail each write in turn and re-run, as
    [`tests/servicenow`](tests/servicenow) does.

Assets imported verbatim from a previously hosted copy are marked as such in their README and are
not edited in the import change; fixes follow as separate changes.

CloudFormation templates must stay update-compatible: customers update existing stacks to newer
releases, and CloudFormation replaces a resource whose logical ID or name changes, which gives a role
a new ARN and breaks the integration until it is re-entered in Straiker. Never rename or remove a
parameter, resource logical ID or default resource name. Add parameters only with a default that keeps
the existing behavior.

## Adding a platform

```text
platforms/<platform>/
  README.md        required, follows platforms/_TEMPLATE.md
  setup.sh         the asset (or setup.ps1, template.yaml, ...)
  teardown.sh      when removal is more than one command
```

1. Copy [`platforms/_TEMPLATE.md`](platforms/_TEMPLATE.md) to `platforms/<platform>/README.md` and
   keep every section, in order: **What this connects**, **What it creates in your account**,
   **Prerequisites**, **Run it**, **Values to paste into Straiker**, **Rotate or remove**,
   **Related**.
2. Write the README from what the asset actually does. "What it creates" is an exact list of
   identities, roles, permissions and scopes; reviewers check it line by line against the code.
3. Add a row to the platform table in the top-level [README](README.md).
4. Add the folder to [`.github/CODEOWNERS`](.github/CODEOWNERS).
5. Run locally before opening a pull request:

   ```bash
   shellcheck platforms/<platform>/*.sh
   bash -n platforms/<platform>/*.sh
   platforms/<platform>/setup.sh --help
   platforms/<platform>/setup.sh --dry-run <arguments>
   tests/<platform>/run.sh                       # if the platform has tests (CI runs them too)
   pwsh -c 'Invoke-ScriptAnalyzer -Path platforms/<platform>/setup.ps1'   # if any
   ```

   State in the pull request what you ran against a real account, and what is not yet verified
   live (also say so in a code comment and in the README).

## Releases

Releases are cut only by pushing a `v*` tag to `main`. The [release workflow](.github/workflows/release.yml)
lints, then publishes each asset as `<platform>-<file>` (for example `databricks-setup.sh`), a
`<platform>.tar.gz` per platform, and `SHA256SUMS`. READMEs link to a pinned release, never to
`main`.
