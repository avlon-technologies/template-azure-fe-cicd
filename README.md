# Azure Frontend CI/CD Pipeline Template

A production-grade CI/CD pipeline template for **GitHub Actions → Azure App Service**, demonstrated with a minimal Vite + React + TypeScript application, using a **milestone-based release strategy**.

Clone it, swap in your own frontend, and get environment promotion (dev → stg → prod), genuine build-once/deploy-many artifacts, blue/green production deploys, and secretless Azure authentication — without designing the pipeline yourself.

## Why this template exists

Most frontend CI/CD examples stop at "build and deploy on push". Real delivery pipelines have to answer harder questions:

- How do I guarantee production runs **the exact bundle** QA tested — not a rebuild of the same commit?
- A React bundle is *compiled*. How do I ship one artifact when the API URL differs per environment?
- How do I deploy to Azure **without storing cloud credentials** in GitHub?
- How do I know a deploy actually worked — and that the *right build* is serving?
- How do I roll back in seconds when a release goes wrong?
- How do I stop a forged or tampered artifact from reaching production?

This template answers all of them with plain GitHub Actions workflows you can read, adapt, and audit. The sample application is deliberately trivial (one page) — **the pipeline is the product**.

## Key features

- **Milestone release strategy** — `feature/*` → `milestone/*` → `main`. No develop, no release branches, no hotfix branches, no environment branches. [Full model](docs/milestone-strategy.md).
- **Genuine build once, deploy many** — the bundle is compiled **exactly once**, on the milestone branch. DEV, STG, and PROD receive byte-identical bytes; only `runtime-config.js` differs, and the deploy *proves* nothing else changed. [How](docs/runtime-configuration.md).
- **Promotion that cannot rebuild** — `promote-staging.yml` contains no build job at all, and the production path has none either. A missing or unverifiable artifact is a hard stop with recovery instructions, never a silent rebuild of untested source.
- **Four production gates** — before prod deploys anything it proves the package originated from a milestone branch, its commit exists in `main`, staging already validated it, and its bytes are the bytes that were built.
- **Verifiable supply chain** — locked dependency install (`pnpm --frozen-lockfile`), blocked post-install scripts with a reviewed allow-list, two independent build-provenance attestations (the file manifest and the sealed archive), an SBOM per deployable build, and CodeQL.
- **Verified deploys** — every deploy ends with a smoke test asserting both that the SPA shell is serving *and* that it reports the intended build label. "Green" means the right build is actually running.
- **Blue/green production deploys** — staged in an App Service slot, smoke-tested on its own hostname, swapped in, smoke-tested again, and **automatically swapped back** if the post-swap test fails.
- **Secretless Azure auth** — OIDC workload identity federation with one environment-scoped identity per environment. The production approval gate controls the *credential*, not just the job.
- **Hardened workflows** — actions pinned to commit SHAs (Dependabot-maintained), least-privilege job permissions, injection-safe input handling, per-environment concurrency, per-job timeouts, self-hosted deploy runners.
- **The pipeline tests itself** — 187 assertions across 10 suites, extracting the workflows' own bash from the YAML at test time so coverage cannot drift from the code CI runs.

## How a change reaches production

```mermaid
graph LR
    feat[feature/*] -->|PR + required checks| ms[milestone/*]
    ms -->|build once, package,<br/>auto-deploy| dev([DEV])
    ms -.->|manual promotion,<br/>same bytes| stg([STG])
    stg -->|green smoke test| tag[build/stg tag]
    ms -->|PR merge commit| main[main]
    tag -.->|gate| main
    main -->|4 gates, same bytes,<br/>blue/green swap| prod([PROD])
    prod -.->|slot swap back| rb[rollback in seconds]
```

1. Features merge into a milestone branch via PR (lint, typecheck, test, and a production build are required checks).
2. Every push to `milestone/*` builds once, seals an immutable package, and deploys it to **DEV**.
3. A coordinator dispatches `promote-staging.yml` to send **those exact bytes** to **STG**; a green deploy tags `build/stg/<label>`.
4. Merging the milestone PR into `main` (merge commit required) runs the four gates and promotes **the same package** to **PROD** via a slot swap, tags `build/prod/<label>`, and creates a GitHub Release.

Full operator procedures: [docs/operations-manual.md](docs/operations-manual.md).

## Repository structure

```
.
├── .github/
│   ├── workflows/
│   │   ├── _build.yml            # Reusable: install, lint, typecheck, test, build ONCE, manifest, attest, SBOM
│   │   ├── _package.yml          # Reusable: seal the tested output into a reproducible, attested archive
│   │   ├── _deploy.yml           # Reusable: verify (×4), apply runtime config, deploy, smoke test, swap, tag
│   │   ├── on-pr.yml             # PRs → required checks + workflow lint + script tests + main-source guard
│   │   ├── on-milestone.yml      # milestone/** → build, package, deploy DEV
│   │   ├── promote-staging.yml   # manual → deploy the existing package to STG (no build job exists here)
│   │   ├── on-main.yml           # main → 4 gates, deploy PROD blue/green, tag, Release
│   │   ├── codeql.yml            # TypeScript static analysis
│   │   ├── reconcile-releases.yml# Audits milestones whose prod run was silently superseded
│   │   └── show-oidc-token.yml   # Educational: inspect the OIDC JWT GitHub mints
│   ├── scripts/                  # Shared bash (provenance, integrity, smoke) + their test suites
│   ├── CODEOWNERS                # Pipeline changes require owner review
│   └── dependabot.yml            # Weekly npm + Actions SHA-pin updates
├── src/                          # Sample React app (replace with yours)
│   ├── lib/env/                  # ← the runtime-config seam: build-once lives or dies here
│   └── lib/build-info.ts         # ← what the smoke test asserts over HTTP
├── public/
│   ├── runtime-config.js         # Per-environment config; the ONE file a deploy may rewrite
│   ├── build-info.js             # Build identity placeholder (regenerated at build time)
│   └── web.config                # IIS SPA routing, security headers, cache rules
├── scripts/write-build-info.mjs  # Stamps the build label into the artifact
└── docs/                         # Guides, operations manual, C4 architecture
```

## Documentation

| Document | What it covers |
|---|---|
| [docs/milestone-strategy.md](docs/milestone-strategy.md) | The branching model, promotion, rollback, artifact lifecycle |
| [docs/runtime-configuration.md](docs/runtime-configuration.md) | **How build-once is achieved for a compiled frontend** — and how to port an existing app |
| [docs/getting-started.md](docs/getting-started.md) | End-to-end setup: Azure, federated identities, runners, GitHub configuration |
| [docs/customization.md](docs/customization.md) | Every file and value to change when adapting the template |
| [docs/operations-manual.md](docs/operations-manual.md) | Releasing, promoting, rolling back, troubleshooting |
| [docs/workload-identity-federation.md](docs/workload-identity-federation.md) | How CI authenticates to Azure with no stored secrets |
| [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) | C4 architecture (context → containers → components → code) |
| [CONTRIBUTING.md](CONTRIBUTING.md) | Branch model, required checks, workflow conventions |
| [SECURITY.md](SECURITY.md) | Security model and vulnerability reporting |

## Prerequisites

**To run the sample app locally:** Node 22.13+ and pnpm 11.

**To deploy your own instance:**

- An Azure subscription with permission to create resource groups, App Services, deployment slots, managed identities, and role assignments
- A GitHub repository with admin access (rulesets, environments, Actions settings)
- A machine to host the **self-hosted deploy runner** (builds stay on GitHub-hosted runners)
- `az` for identity setup; `gh` is used throughout the docs
- Per environment: a resource group and an App Service; prod additionally needs a deployment slot for blue/green

## Quick start (local)

```sh
pnpm install
pnpm dev
```

Then run the same gates CI runs:

```sh
pnpm lint && pnpm typecheck && pnpm test && pnpm build
```

`pnpm build` writes `dist/` with `runtime-config.js` (local defaults) and `build-info.js` (the build identity). There is no `--mode` flag and no per-environment `.env` file — that is the point.

## Quick start (deploy your own)

Condensed from [docs/getting-started.md](docs/getting-started.md):

1. **Get the code** — use this repo as a template, with `main` as the default branch.
2. **Provision Azure** — per environment: a resource group and an App Service; a staging slot on prod.
3. **Create federated identities** — one managed identity per environment, each trusting `repo:<owner>/<repo>:environment:<env>`, with `Website Contributor` on that environment's resource group only.
4. **Register a self-hosted runner** — deploy jobs run there so they egress from an allowlistable IP.
5. **Configure GitHub** — environments, variables, rulesets (below).
6. **Deploy** — push a `milestone/*` branch; the pipeline builds, tests, packages, deploys to DEV, and smoke-tests the result.

## Required GitHub configuration

There are **no cloud credentials** stored anywhere — Azure authentication is OIDC.

### Repository variables

| Variable | Value |
|---|---|
| `AZURE_TENANT_ID` | your Entra ID tenant ID |
| `AZURE_SUBSCRIPTION_ID` | your subscription ID |

Tenant and subscription IDs are addressing information, not credentials ([why](docs/workload-identity-federation.md#why-the-workflow-files-contain-no-secrets)).

### Repository secrets

| Secret | When |
|---|---|
| `NPM_PACKAGES_TOKEN` | only for a private npm registry (`read:packages`) |
| `AZURE_PUBLISH_PROFILE_DEV` / `_STG` / `_PROD` | only as a temporary fallback where a federated credential doesn't exist yet |

### Environments (`dev`, `stg`, `prod`)

| Variable | Required | Value |
|---|---|---|
| `AZURE_CLIENT_ID` | yes | that environment's managed identity |
| `APP_SERVICE_NAME` | yes | the App Service |
| `RESOURCE_GROUP` | yes | that environment's resource group |
| `RUNTIME_CONFIG_JSON` | yes | JSON object of public runtime config |
| `SLOT_NAME` | no | deploy into a named slot |
| `STAGING_SLOT` | prod | slot used for blue/green |
| `SITE_URL` | no | smoke-test URL override (custom domain / gateway) |
| `DEPLOY_ALERT_WEBHOOK` | no | chat webhook for failed deploys |

On **prod**: configure **required reviewers** and a **deployment branch policy (`main` only)**. Because the federated credential is environment-scoped, these gate the credential itself — not just the job.

### Repository settings

| Setting | Value |
|---|---|
| Default branch | `main` |
| Merge strategy on `main` | **merge commits only** (squash/rebase break promotion) |
| Workflow permissions | default token **read-only** |
| Rulesets for `main` and `milestone/**` | PR required; `build / Build & Test`, `Lint workflows`, `Test workflow scripts` required; `main` additionally `Guard main source branch` |

## The workflows

| Workflow | Trigger | What it does |
|---|---|---|
| `on-pr.yml` | PRs to `milestone/**`, `main` | Lint, typecheck, test, production build; actionlint + shellcheck; the workflow-script suites; guards that PRs into `main` come from `milestone/*` |
| `on-milestone.yml` | Push to `milestone/**`; dispatch | Build **once**, package, deploy to **DEV** |
| `promote-staging.yml` | Manual dispatch | Locate the provenance-verified package and deploy it to **STG**. No build job exists in this file |
| `on-main.yml` | Push to `main`; dispatch | Four gates, then promote the same package to **PROD** blue/green, tag, Release. Dispatch with a `label` to roll back |
| `_build.yml` | Called | Install, lint, typecheck, test, build, stamp identity, manifest, attest, SBOM |
| `_package.yml` | Called | Seal the tested output into a reproducible, attested, sha256-pinned archive |
| `_deploy.yml` | Called | Verify digest + attestation + manifest + metadata, apply runtime config (and prove only it changed), deploy, smoke test, swap, tag, alert |
| `codeql.yml` | PRs, milestone pushes, weekly | TypeScript static analysis |
| `reconcile-releases.yml` | Weekdays; dispatch | Audits merged milestones whose prod run was silently superseded |
| `show-oidc-token.yml` | Manual | Prints decoded OIDC claims for federated-credential setup |

Deploys to the same environment serialize via concurrency groups (`deploy-dev` / `deploy-stg` / `deploy-prod`); superseded PR builds are cancelled.

## Verification and rollback

- Every deploy asserts `GET /` serves the SPA shell **and** `GET /build-info.js` reports the deployed label.
- Every stg/prod deploy tags `build/<env>/<label>`; tags are immutable and are the promotion gate's evidence.
- **Instant rollback**: the previous release sits in the staging slot after every swap — one `az webapp deployment slot swap` brings it back.
- **Audited rollback**: `gh workflow run on-main.yml --ref main -f label=<label>` re-runs every gate against an older package.

## Security model

- **No stored cloud credentials.** OIDC tokens are job-scoped, short-lived, and bound to a repo *and* a GitHub environment.
- **Blast-radius isolation.** Each environment's identity holds `Website Contributor` on *only* its own resource group.
- **Least-privilege tokens.** The default `GITHUB_TOKEN` is read-only; each job declares exactly what it needs.
- **Supply-chain pinning.** Actions pinned to full commit SHAs; `pnpm --frozen-lockfile`; dependency post-install scripts blocked by default with a reviewed allow-list.
- **Nothing unverifiable ships.** Artifact names are forgeable, so the promotion path verifies producing run, branch, digest, attestation, and per-file manifest before any deploy.
- **Injection-safe workflows.** Inputs reach shell via `env:`, never interpolation; runtime config is rendered with `jq`, build info with `JSON.stringify`; labels are charset-restricted because they become artifact names and git tags.

## Maintenance

- **Dependencies:** Dependabot opens weekly PRs for npm packages and Actions SHA pins. When bumping an action manually, update the SHA **and** its `# vX.Y.Z` comment together.
- **Node/pnpm upgrades:** update `package.json` (`engines`, `packageManager`) and the `node-version`/`pnpm-version` inputs in `_build.yml` together.
- **Template upgrades:** pull upstream workflow changes selectively; your customized values live in the files listed in [customization](docs/customization.md).

## License

This repository does not currently include a license file. Until one is added, the code is under default copyright.
