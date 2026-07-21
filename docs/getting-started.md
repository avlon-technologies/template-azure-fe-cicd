# Getting Started

End-to-end setup: Azure resources, federated deploy identities, self-hosted runners, GitHub configuration, first deploy. Budget an hour for a first run-through.

## Prerequisites

- An Azure subscription with permission to create resource groups, App Services, deployment slots, user-assigned managed identities, and role assignments
- A GitHub repository with admin access (rulesets, environments, and Actions settings must be configured)
- A machine to host the **self-hosted deploy runner** (builds stay on GitHub-hosted runners)
- [Azure CLI](https://learn.microsoft.com/cli/azure/) (`az`) for identity setup; [GitHub CLI](https://cli.github.com/) (`gh`) is used throughout
- Node 22.13+ and pnpm 11 to run the app locally

## Step 1 — Get the code

Use this repository as a template (or fork it) into your own GitHub repository, with **`main` as the default branch**.

```sh
git clone <your-repo>
cd <your-repo>
pnpm install
pnpm dev
```

## Step 2 — Provision Azure resources

Per environment (`dev`, `stg`, `prod`):

| Resource | Notes |
|---|---|
| Resource group | e.g. `rg-web-<env>-ue2` — the blast-radius boundary for that environment's deploy identity |
| App Service plan | shared per environment is fine; prod should be isolated |
| App Service (Windows) | serves the static bundle; `public/web.config` supplies SPA routing and security headers |
| **Deployment slot** (prod, recommended) | named e.g. `staging` — required for blue/green. `slot-swap: true` in `on-main.yml` stages here, smoke tests it, then swaps |

The App Service needs no runtime configuration of its own: the app is static files, and everything environment-specific arrives in `runtime-config.js` at deploy time.

> **Linux App Service instead?** Everything works except `web.config`, which is IIS-specific. Serve the bundle with a startup command or a `staticwebapp`-style rewrite config, and keep the two rules that matter: SPA fallback to `index.html`, and `no-cache` on `index.html`, `runtime-config.js`, and `build-info.js`.

If the site's inbound access is IP-restricted, allow the self-hosted runner's egress IP (Step 4) so smoke tests can reach it.

## Step 3 — Create federated deploy identities

One user-assigned managed identity per environment, with **no stored credential anywhere**. See [workload-identity-federation.md](workload-identity-federation.md) for how this works.

```sh
ENV=dev
REPO=your-org/your-repo
RG=rg-web-$ENV-ue2
APP=web-$ENV-ue2
LOCATION=eastus2

# 1. The identity
az identity create --name mi-github-web-$ENV --resource-group $RG --location $LOCATION

CLIENT_ID=$(az identity show --name mi-github-web-$ENV --resource-group $RG --query clientId -o tsv)
PRINCIPAL_ID=$(az identity show --name mi-github-web-$ENV --resource-group $RG --query principalId -o tsv)

# 2. Trust GitHub — scoped to the repo AND the environment, so a job that has
#    not passed the environment's protection rules cannot obtain this token.
az identity federated-credential create \
  --name github-$ENV \
  --identity-name mi-github-web-$ENV \
  --resource-group $RG \
  --issuer https://token.actions.githubusercontent.com \
  --subject "repo:$REPO:environment:$ENV" \
  --audiences api://AzureADTokenExchange

# 3. Least privilege: write access to this environment's resource group only.
az role assignment create \
  --assignee-object-id $PRINCIPAL_ID --assignee-principal-type ServicePrincipal \
  --role "Website Contributor" \
  --scope $(az group show --name $RG --query id -o tsv)
```

Repeat for `stg` and `prod`. A compromised dev pipeline cannot touch prod, because dev's identity has no permission there.

Verify the subject string with the **Show OIDC Token Claims** workflow (`gh workflow run show-oidc-token.yml`) — the `sub` claim it prints must match the federated credential exactly.

## Step 4 — Register a self-hosted deploy runner

Deploy jobs run on self-hosted runners (`runs-on: ["self-hosted"]` in `_deploy.yml`) so they egress from an IP your App Service access restrictions can allowlist, and so production deploys are not executed on shared infrastructure.

Settings → Actions → Runners → New self-hosted runner, then on the host:

```sh
./config.sh --url https://github.com/your-org/your-repo --token <token> --labels self-hosted
./run.sh   # or install as a service
```

The runner needs `az`, `gh`, `curl`, `jq`, and `tar` on PATH.

Hardening, once you have more than one runner: give each environment's runner a distinct label and pin it per environment, so prod deploys only ever run on isolated prod hardware:

```yaml
# in on-main.yml's deploy job
runner-labels: '["self-hosted", "prod-deploy"]'
```

Without a registered runner, deploy jobs queue forever — that is the first symptom to check if a deploy never starts.

## Step 5 — Configure GitHub

### Repository variables

Settings → Secrets and variables → Actions → Variables:

| Variable | Value |
|---|---|
| `AZURE_TENANT_ID` | your Entra ID tenant ID |
| `AZURE_SUBSCRIPTION_ID` | your subscription ID |

Tenant and subscription IDs are addressing information, not credentials — see [why](workload-identity-federation.md#why-the-workflow-files-contain-no-secrets).

### Repository secrets

There are **no cloud credentials** here. Only:

| Secret | When needed |
|---|---|
| `NPM_PACKAGES_TOKEN` | only if the app installs from a private npm registry (`read:packages`) |
| `AZURE_PUBLISH_PROFILE_DEV` / `_STG` / `_PROD` | only as a temporary fallback where a federated credential does not exist yet — see [Deploy authentication](#deploy-authentication) |

These are repository secrets rather than environment secrets on purpose: the jobs that call the reusable workflows do not themselves declare an `environment:`, so environment-scoped secrets are not visible to them. Environment *variables* are, because `_deploy.yml`'s own job declares the environment.

### Environments

Settings → Environments — create `dev`, `stg`, `prod`, each with:

| Variable | Required | Value |
|---|---|---|
| `AZURE_CLIENT_ID` | yes (OIDC) | client ID of that environment's managed identity |
| `APP_SERVICE_NAME` | yes | the App Service name |
| `RESOURCE_GROUP` | yes | that environment's resource group |
| `RUNTIME_CONFIG_JSON` | yes | JSON object of public config — see [runtime-configuration.md](runtime-configuration.md) |
| `SLOT_NAME` | no | deploy into a named slot instead of the production slot |
| `STAGING_SLOT` | prod | slot used for blue/green staging (required when `slot-swap: true`) |
| `SITE_URL` | no | URL the smoke test uses instead of the App Service hostname (custom domain or gateway) |
| `DEPLOY_ALERT_WEBHOOK` | no | chat webhook (`{"text": …}`) that failed deploys are pushed to |

On **prod**, additionally configure:

- **Required reviewers** — the human approval gate on production deploys
- **Deployment branch policy: `main` only**

Both are part of the security model, not optional hardening. The federated credential is scoped to `environment:prod`, so these rules gate the *token*, not just the job.

### Repository settings

| Setting | Where | Value |
|---|---|---|
| Default branch | Settings → General | `main` |
| Merge strategy on `main` | Settings → General / ruleset | **merge commits only** — squash and rebase break promotion |
| Workflow permissions | Settings → Actions → General | default token: **read-only** |
| Rulesets | Settings → Rules | see below |

### Rulesets

**`main`:**
- Require a pull request before merging
- Require status checks: `build / Build & Test`, `Guard main source branch`, `Lint workflows`, `Test workflow scripts`
- Allow merge commits only; block force pushes
- Require code-owner review (pairs with `.github/CODEOWNERS`)

**`milestone/**`:**
- Require a pull request before merging
- Require status checks: `build / Build & Test`, `Lint workflows`, `Test workflow scripts`
- Block force pushes — the build label is derived from commit height, and rewriting history changes labels

Add `Analyze TypeScript` (CodeQL) as a required check once it has run at least once.

## Deploy authentication

`_deploy.yml` selects its credential automatically:

```mermaid
flowchart LR
    A{AZURE_CLIENT_ID<br/>set on the environment?} -->|yes| B[OIDC: azure/login<br/>short-lived, environment-scoped]
    A -->|no| C{publish-profile<br/>secret supplied?}
    C -->|yes| D[publish profile<br/>no az, no slot swap]
    C -->|no| E[refuse to deploy]
```

OIDC is the intended state. The publish-profile path exists so the template can run against infrastructure whose federated credentials are not provisioned yet — but a publish profile is a long-lived credential with full site write, and it cannot perform a slot swap (that needs `az`), so blue/green is unavailable on that path. Migrating later is purely additive: create the identity, set `AZURE_CLIENT_ID`, delete the secret. No workflow changes.

## Step 6 — First deploy

```sh
git checkout -b milestone/2026.07
git push -u origin milestone/2026.07
```

The push runs `on-milestone.yml`: install → lint → typecheck → test → build → package → deploy to DEV → smoke test. Watch it in the Actions tab; the run summary ends with the deployed URL, the package digest, and the runtime-config hash.

Then:

```sh
# Promote the same bytes to STG
gh workflow run promote-staging.yml -f milestone-branch=milestone/2026.07

# Ship it: open a PR into main and merge it with a merge commit
gh pr create --base main --head milestone/2026.07 --title "Milestone 2026.07"
```

## Troubleshooting the first run

| Symptom | Cause |
|---|---|
| Deploy job never starts | no self-hosted runner registered, or none with the required labels |
| `AADSTS70021: No matching federated identity record` | the credential's subject does not match `repo:<owner>/<repo>:environment:<env>` — compare with `show-oidc-token.yml` |
| `No deploy credential for '<env>'` | neither `AZURE_CLIENT_ID` nor a publish-profile secret is set |
| `No runtime configuration supplied` | `RUNTIME_CONFIG_JSON` is not set on that environment |
| Smoke test times out reporting `<none>` | the runner cannot reach the site (IP restrictions), or `SITE_URL` points somewhere else |
| Smoke test reports the *previous* label | `index.html` / `build-info.js` are being cached — check the `no-cache` rules in `web.config` |
| `startup_failure` with no logs | a caller granted fewer permissions than the reusable workflow's job requests |

A fuller table lives in the [operations manual](operations-manual.md#troubleshooting).
