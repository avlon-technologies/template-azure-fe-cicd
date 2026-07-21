# C2 — Containers

The separately deployable/runnable pieces and how they communicate.

```mermaid
graph TB
    subgraph GitHub
        SRC[(Repository)]
        subgraph Actions
            CI[on-pr.yml<br/>validation only]
            MS[on-milestone.yml<br/>build + package + DEV]
            PS[promote-staging.yml<br/>no build job exists]
            MAIN[on-main.yml<br/>4 gates + PROD]
        end
        STORE[(Artifact store<br/>webapp-sha.pkg<br/>.label / .sha256 markers<br/>SBOM)]
        ATT[(Attestations)]
    end

    subgraph Azure
        DEV[App Service dev]
        STG[App Service stg]
        subgraph prod[App Service prod]
            SLOT[staging slot]
            LIVE[live slot]
        end
    end

    RUNNER[Self-hosted<br/>deploy runner]

    SRC --> CI
    SRC --> MS
    MS --> STORE
    MS --> ATT
    STORE --> PS
    STORE --> MAIN
    MS -->|deploy| RUNNER
    PS -->|deploy| RUNNER
    MAIN -->|deploy| RUNNER
    RUNNER --> DEV
    RUNNER --> STG
    RUNNER --> SLOT
    SLOT -->|swap after<br/>green smoke test| LIVE
```

## Containers

| Container | Technology | Responsibility |
|---|---|---|
| **React SPA** | Vite 7, React 19, TypeScript | The application. Static files; no server-side runtime |
| **Package** | `.tar.gz` (`metadata.json` + `site/`) | The unit of promotion. Sealed once, reproducible, sha256-pinned, attested |
| **Reusable workflows** | GitHub Actions (`_build`, `_package`, `_deploy`) | Mechanism — how to build, seal, and deploy |
| **Entry workflows** | GitHub Actions (`on-pr`, `on-milestone`, `promote-staging`, `on-main`) | Policy — what may reach which environment, and when |
| **Shared scripts** | Bash (`.github/scripts/`) | The security controls: provenance, integrity, smoke testing. Sourced by workflows, independently tested |
| **Self-hosted runner** | VM/container with `az`, `gh`, `curl`, `jq`, `tar` | Executes deploys from an allowlistable egress IP |
| **App Services** | Azure App Service (Windows/IIS) | Serve the bundle. Prod has a staging slot for blue/green |

## Deployment topology per environment

| | dev | stg | prod |
|---|---|---|---|
| Trigger | push to `milestone/*` | manual dispatch | merge to `main` |
| Builds? | **yes — the only build** | no | no |
| Approval | none | optional | required reviewers |
| Slots | single | single | live + staging (swap) |
| Deployment tag | none | `build/stg/<label>` | `build/prod/<label>` |
| Identity | `mi-github-web-dev` | `mi-github-web-stg` | `mi-github-web-prod` |
| RBAC scope | `rg-web-dev` | `rg-web-stg` | `rg-web-prod` |

## Communication

- **Workflow → workflow**: `workflow_call` with typed inputs and declared secrets. A called workflow can never exceed its caller's permission grant.
- **Job → job (same run)**: artifacts. `_build.yml` uploads `dist/`; `_package.yml` downloads and seals it.
- **Run → run (across time)**: artifacts plus **marker artifacts whose names carry values** (`.label.<label>`, `.sha256.<hex>`). A promotion reads what to deploy from a provenance-verified run without downloading anything.
- **Runner → Azure**: OIDC token exchange, then `azure/webapps-deploy` and `az` for slot operations.
- **Runner → site**: HTTPS smoke test, which is why the runner's egress must reach the site.

## Why markers instead of a database

The promotion path needs to answer "what label and digest belong to commit X" cheaply, months later, without trusting anything mutable. Encoding the values in artifact *names* means the answer lives in the same immutable, retention-bounded store as the artifact itself, is readable with one API call, and is only consulted after the producing run has been provenance-verified. No extra service, no extra credential, nothing that can be edited after the fact.
