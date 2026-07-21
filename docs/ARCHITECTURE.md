# Architecture

This document describes the system using the [C4 model](https://c4model.com/): hierarchical diagrams that zoom from the system's place in the world down to individual code elements.

> **How to read this.** The intent is *spec-first*: these documents describe the system we want, independent of any one implementation. The current React / GitHub Actions / Azure App Service implementation is one realization and is used throughout as a concrete example — but the architecture (a static single-page application delivered by a fully automated, milestone-promoted, blue/green pipeline with a verifiable supply chain) is the durable part. If the docs and the code disagree, that is a bug in one of them.

## What the system is

A static React single-page application, used as the reference implementation for a production-grade **CI/CD delivery pipeline**. The interesting architecture is not the application (one page) — it is the **path to production**: how a commit becomes a verified, promoted, rolled-back-able release across three environments, with no long-lived secrets and a complete audit trail.

## The four levels

| Level | Question it answers | Folder |
|---|---|---|
| **C1 — Context** | Who and what uses the system, and what it depends on? | [`c1-context/`](c1-context/README.md) |
| **C2 — Containers** | What are the separately deployable pieces, and how do they communicate? | [`c2-containers/`](c2-containers/README.md) |
| **C3 — Components** | What are the major building blocks inside each container? | [`c3-components/`](c3-components/README.md) |
| **C4 — Code** | How are the key components implemented? | [`c4-code/`](c4-code/README.md) |

## Architecture at a glance

```mermaid
graph TB
    dev([Developer]) -->|git push / PR| repo
    subgraph GitHub
        repo[(Source + Actions)]
        art[(Artifact store:<br/>package + markers<br/>+ attestations)]
        repo --> art
    end
    art -->|OIDC deploy,<br/>same bytes| azure
    subgraph Azure
        appdev[App Service: dev]
        appstg[App Service: stg]
        appprod[App Service: prod<br/>+ staging slot<br/>blue/green]
    end
    user([Browser]) -->|HTTPS| appprod
    appprod -->|XHR| api[(Backend API<br/>separate system)]
```

## Cross-cutting principles

These hold at every level and are the "why" behind most decisions:

- **Build once, promote many.** The bundle is compiled exactly once, on the milestone branch, and the *same bytes* move dev → stg → prod. Environments differ only by `runtime-config.js`, never by rebuild. This is the principle a frontend pipeline most often fails to honour — see [runtime-configuration.md](runtime-configuration.md).
- **Every deploy is verified.** No deploy reports success until a smoke test confirms the app answers *and* is serving the exact build intended.
- **No long-lived secrets.** Azure authentication is OIDC workload-identity federation, environment-scoped, so the production approval gate controls the *credential*, not just the job.
- **Nothing unverifiable ships.** Artifact names are forgeable, so the promotion path verifies the producing run, the originating branch, the archive digest, a GitHub-signed attestation, and a per-file manifest before any deploy.
- **Immutable, auditable releases.** Deployment tags record exactly what was tested and shipped. Promotion to prod is gated on proof of a green staging deploy.
- **Fast, safe rollback.** Production is blue/green: bad bytes never receive user traffic, and the previous release is one slot swap away.
- **Failures are hard stops.** Where the source template would have to choose between "rebuild" and "fail", it fails — with recovery instructions. A silent rebuild would destroy the build-once guarantee at exactly the moment it matters.

## Related documents

- [`milestone-strategy.md`](milestone-strategy.md) — the branching and release model
- [`runtime-configuration.md`](runtime-configuration.md) — how build-once is achieved for a compiled frontend
- [`getting-started.md`](getting-started.md) — first-time setup
- [`customization.md`](customization.md) — adapting the template
- [`operations-manual.md`](operations-manual.md) — the operator's runbook
- [`workload-identity-federation.md`](workload-identity-federation.md) — secretless Azure auth
- `CLAUDE.md` (repo root) — orientation for AI/automated contributors
