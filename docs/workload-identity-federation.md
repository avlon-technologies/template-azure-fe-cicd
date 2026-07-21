# Workload Identity Federation

How CI authenticates to Azure with no stored secrets.

## The problem with stored credentials

The conventional approach puts a credential in GitHub — a publish profile, a service principal secret, a connection string. Every one of them shares the same weaknesses: it is long-lived, it is valid from anywhere, it grants the same access to every job that can read it, and rotating it is a manual task that gets deferred. A leaked publish profile is full write access to the site until somebody notices.

Federation removes the credential entirely.

## How it works

```mermaid
sequenceDiagram
    participant J as Deploy job<br/>(environment: prod)
    participant G as GitHub OIDC issuer
    participant E as Entra ID
    participant A as Azure

    J->>G: request token (id-token: write)
    G-->>J: JWT — sub: repo:org/repo:environment:prod
    J->>E: exchange JWT for an access token
    E->>E: does a federated credential trust<br/>this issuer + subject + audience?
    E-->>J: short-lived access token
    J->>A: deploy (Website Contributor on rg-web-prod only)
```

1. GitHub mints a short-lived JWT for the job, signed by its own OIDC issuer. The token asserts facts about the job: repository, workflow, ref, and — because the job declares `environment: prod` — the environment.
2. `azure/login` exchanges that JWT for an Azure access token.
3. Entra ID accepts the exchange only if a **federated credential** on the managed identity trusts that exact issuer, subject, and audience.
4. The resulting token is short-lived and scoped to whatever RBAC that identity holds.

Nothing is stored. Nothing can be replayed from a laptop. The token cannot be requested by a job that has not satisfied the environment's protection rules.

## Why the subject is environment-scoped

This template uses:

```
repo:<owner>/<repo>:environment:<env>
```

That single choice is what gives the production approval gate real teeth. GitHub only puts `environment:prod` in the token for a job that declared `environment: prod` — and such a job does not start until the environment's **required reviewers** have approved and its **deployment branch policy** (`main` only) is satisfied.

So the human approval is not merely a UI speed bump in front of a job that already holds credentials: without approval, the credential is never issued.

The alternatives are weaker for this purpose:

| Subject form | Effect |
|---|---|
| `repo:org/repo:ref:refs/heads/main` | any job on `main` can deploy — approval gates are bypassable by adding a workflow |
| `repo:org/repo:pull_request` | PR jobs, including from forks in some configurations. Never use for deploys |
| `repo:org/repo:environment:prod` | **only** jobs that passed the prod environment's rules ✅ |

## Blast radius

One identity per environment, each with `Website Contributor` scoped to **its own resource group only**:

```mermaid
flowchart LR
    subgraph GitHub
        D[dev job] & S[stg job] & P[prod job]
    end
    D --> MID[mi-github-web-dev] --> RGD[(rg-web-dev)]
    S --> MIS[mi-github-web-stg] --> RGS[(rg-web-stg)]
    P --> MIP[mi-github-web-prod] --> RGP[(rg-web-prod)]
```

A compromised dev pipeline can damage dev. It cannot reach stg or prod, because dev's identity has no role assignment there. This is why the identities are separate rather than one identity with three scopes.

## Why the workflow files contain no secrets

`AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID`, and `AZURE_CLIENT_ID` are stored as plain **variables**, not secrets. They are addressing information — *which* directory, *which* subscription, *which* identity — not authorisation. Knowing all three grants nothing: the exchange still fails without a GitHub-signed token whose subject matches a federated credential you cannot forge.

Storing them as secrets would be security theatre with a real cost: masked values are far harder to debug when a deploy fails.

## Verifying the setup

Run the **Show OIDC Token Claims** workflow:

```sh
gh workflow run show-oidc-token.yml
```

It mints a token with a deliberately non-Azure audience (so it cannot be exchanged for Azure access even while unexpired) and prints the decoded claims. The `sub` claim it shows must match your federated credential's subject **exactly** — this is the single most common setup mistake, and `AADSTS70021: No matching federated identity record` is what it looks like.

## Permissions the workflows request

| Permission | Where | Why |
|---|---|---|
| `id-token: write` | deploy, build (when attesting), package | mint the OIDC token |
| `contents: read` | build, package | check out the repo |
| `contents: write` | deploy | create deployment tags |
| `attestations: write` | build, package | sign build provenance |
| `actions: read` | deploy | download the package from its producing run |
| `security-events: write` | codeql | upload scanning results |

The repository's default token is **read-only**; every job declares exactly what it needs. A reusable workflow can never exceed its caller's grant, which is why `_build.yml` declares no job-level permissions at all — it inherits the caller's, so fork PRs (which can never be granted `id-token: write`) still work.

## The publish-profile fallback

`_deploy.yml` accepts a publish profile when an environment has no `AZURE_CLIENT_ID`, so the template can run against infrastructure whose federated credentials do not exist yet.

Understand what it costs: a publish profile is a long-lived credential with full site write, valid from anywhere, not bound to an environment approval, and it provides no `az` session — so **blue/green slot swaps are unavailable** on that path and production deploys go straight to the live slot.

Migrating off it is purely additive: create the identity and federated credential (Step 3 of [getting-started](getting-started.md)), set `AZURE_CLIENT_ID` on the environment, delete the secret. No workflow changes — `_deploy.yml` switches automatically and the run summary's `Auth` row tells you which path was taken.
