# The Milestone Release Strategy

This template replaces GitFlow with a milestone-based release strategy. There are exactly three kinds of branch and one artifact per commit.

## Branches

| Branch | Cut from | Merges into | Lifetime |
|---|---|---|---|
| `feature/*` | a milestone branch | that milestone branch (PR) | days |
| `milestone/*` | `main` | `main` (PR, merge commit) | a milestone |
| `main` | — | — | permanent |

There is **no** `develop`, **no** `release/*`, **no** `hotfix/*`, **no** `support/*`, and **no** environment branches. Environments are not branches; they are destinations for one artifact.

An urgent production fix is a short-lived milestone branch (`milestone/hotfix-login`, say) cut from `main`. It travels the identical path — DEV, then STG, then PROD — because a fix that skips validation is exactly the change most likely to need it.

```mermaid
gitGraph
    commit id: "main"
    branch milestone/2026.07
    checkout milestone/2026.07
    branch feature/search
    commit id: "search"
    checkout milestone/2026.07
    merge feature/search
    commit id: "→ DEV, then STG"
    checkout main
    merge milestone/2026.07 tag: "→ PROD"
```

## Milestone names

`milestone/<name>`, where `<name>` matches `[0-9A-Za-z.-]+`. Date-based (`milestone/2026.07`), themed (`milestone/checkout-revamp`), and semver-shaped (`milestone/1.4.0`) names are all valid.

The charset is enforced in three places, deliberately: the PR guard (`on-pr.yml`) before the merge, the label derivation (`on-milestone.yml`) before the build, and the promotion resolver (`promote-staging.yml`) before a deploy. The name becomes part of a build label, which becomes artifact names, marker names, and git tags — none of which accept arbitrary characters.

## Build labels

```
ms-<milestone-name>.<commit-height>        e.g.  ms-2026.07.42
```

The label is a **pure function of the commit**: `git rev-list --count HEAD` on the milestone branch. Every build of a given commit derives the same label, which is what lets a promotion resolve a package weeks later without rebuilding it and without a mutable registry of names.

## The path to production

```mermaid
flowchart TD
    PR[PR into milestone/*] -->|lint, typecheck, test, prod build| ok{green?}
    ok -->|no| PR
    ok -->|yes| M[push to milestone/*]

    M --> B["_build.yml — the ONLY build<br/>dist/ + build-info.js + SHA256SUMS<br/>+ provenance attestation + SBOM"]
    B --> P["_package.yml<br/>seal tar.gz + metadata.json<br/>+ sha256 + attestation"]
    P --> DEV([DEV<br/>automatic])

    DEV -.->|manual: promote-staging.yml| STG([STG<br/>same bytes])
    STG -->|green smoke test| TAG[tag build/stg/label]

    M ==>|PR merge commit| MAIN[main]
    MAIN --> G{"4 PROD gates"}
    TAG -.->|gate 3| G
    G -->|all pass| PROD([PROD<br/>same bytes, slot swap])
    G -->|any fail| STOP[hard stop<br/>never rebuilds]
    PROD --> REL[tag build/prod/label<br/>+ GitHub Release]
```

### DEV — automatic

Every push to a milestone branch runs the full CI gate, builds **once**, seals the result, and deploys it. DEV is where the milestone lives day to day. Dev deploys are not tagged: they are disposable, and the Deployments view plus run history are the record.

### STG — manual promotion, no rebuild

`promote-staging.yml` is a `workflow_dispatch`. Give it the milestone branch (and optionally a specific commit on it); it finds the package that DEV has been running, verifies its provenance, and deploys those exact bytes.

The workflow contains **no build or package job at all**. "Promotion accidentally rebuilt" is not a state it can reach — this is enforced structurally rather than by a conditional, and asserted by `locate-artifact.test.sh`.

A successful STG deploy tags the commit `build/stg/<label>`. That tag is the audit trail for QA/UAT *and* the input to PROD gate 3.

### PROD — merge to main

Merging the milestone PR into `main` triggers `on-main.yml`. Before anything is deployed it proves four things:

| # | Gate | How |
|---|---|---|
| 1 | The package originated from a milestone branch | `find_verified_artifact` requires the producing run to be `on-milestone.yml`, building this exact commit, triggered by push/dispatch, on a `milestone/*` branch. Re-asserted at deploy time from the package's own `metadata.json`. |
| 2 | The commit exists in `main` | `git merge-base --is-ancestor <sha> origin/main` |
| 3 | It was already validated in STG | a `build/stg/<label>` tag must point at that commit, and its label must match |
| 4 | The bytes are the built bytes | package sha256 pin + `gh attestation verify` + `sha256sum -c` of the manifest |

Any failure is a **hard stop** with recovery instructions. There is no build job on this path, so "fall back to rebuilding untested source for production" is not reachable.

Production then deploys blue/green (see below), tags `build/prod/<label>`, and creates a GitHub Release `release/<label>`.

`main` must be configured to allow **merge commits only** — the promotion path finds the milestone head as the merge commit's second parent, and a squash or rebase merge destroys that link. The pipeline detects it and refuses rather than guessing.

## Blue/green and rollback

```mermaid
flowchart LR
    A[deploy to<br/>staging slot] --> B{smoke test<br/>slot URL}
    B -->|fail| STOP[abort<br/>production untouched]
    B -->|pass| C[slot swap]
    C --> D{smoke test<br/>live URL}
    D -->|pass| E[done]
    D -->|fail| F[swap back<br/>job still fails]
```

Bad bytes never receive user traffic: they are proven healthy on the staging slot's own hostname first. If the *post-swap* test fails, the previous release — which the swap moved into the staging slot — is swapped straight back.

Three ways to roll back, fastest first:

1. **Immediate** — swap the slots back in the Azure portal or with `az webapp deployment slot swap`. The previous release is sitting in the staging slot. Seconds.
2. **Re-deploy a known-good label** — dispatch `on-main.yml` with `label: ms-2026.07.41`. It resolves the label's deployment tag to a commit, re-runs every gate, and deploys that package. Minutes, fully audited.
3. **Fix forward** — a new milestone branch through the normal path.

Rollback by label works for any package still inside the 90-day artifact retention window. Beyond that, the commit must be rebuilt through a milestone branch (documented, deliberate, and not silent).

## Artifact lifecycle

```mermaid
flowchart LR
    C[commit on<br/>milestone/*] --> BUILD["pnpm build<br/>(exactly once)"]
    BUILD --> DIST["dist/<br/>+ build-info.js<br/>+ SHA256SUMS"]
    DIST --> ATT1[attestation<br/>over SHA256SUMS]
    DIST --> SEAL["webapp-sha.tar.gz<br/>metadata.json + site/"]
    SEAL --> ATT2[attestation<br/>over the archive]
    SEAL --> MK["markers:<br/>.label.&lt;label&gt;<br/>.sha256.&lt;hex&gt;"]
    MK --> DEVD([DEV])
    MK --> STGD([STG])
    MK --> PRODD([PROD])
```

One commit produces one package, retained 90 days, with two independent attestations (the manifest and the archive) and two marker artifacts whose *names* carry the label and digest — so a promotion can resolve what to deploy without downloading anything.

The only file that differs between environments is `runtime-config.js`, written at deploy time and verified to be the *only* thing that changed. See [runtime-configuration.md](runtime-configuration.md).

## What was removed from GitFlow, and why it isn't missed

| GitFlow element | Replacement |
|---|---|
| `develop` | the milestone branch is the integration branch |
| `release/X.Y.Z` | the milestone branch *is* the release candidate, from its first commit |
| release-candidate rebuild before STG | there is no rebuild; STG receives the DEV bytes |
| `hotfix/*`, `support/*` | a short-lived milestone branch, same path |
| back-merge / backport PRs | nothing to back-merge: milestones are cut from `main` |
| semver parsed from merge subjects | commit-derived labels, resolved from markers and tags |
