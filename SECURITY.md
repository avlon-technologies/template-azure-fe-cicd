# Security

## Reporting a vulnerability

Report suspected vulnerabilities privately via GitHub Security Advisories (Security → Report a vulnerability), not as a public issue. Include the affected workflow or script, the impact, and a reproduction if you have one.

## Security model

### No stored cloud credentials

Azure authentication uses OIDC workload identity federation. Tokens are job-scoped, short-lived, and bound to a specific repository **and** GitHub environment. Because the federated credential's subject is `repo:<owner>/<repo>:environment:<env>`, the production approval gate controls whether the credential is issued at all — not merely whether a job that already holds credentials proceeds.

The publish-profile fallback in `_deploy.yml` is a documented compatibility path for environments without a federated credential. It is a long-lived credential with full site write and should be treated as a temporary measure; see [docs/workload-identity-federation.md](docs/workload-identity-federation.md#the-publish-profile-fallback).

### Blast-radius isolation

One deploy identity per environment, each with `Website Contributor` scoped to **only** its own resource group. A compromised dev pipeline cannot reach stg or prod.

### Least-privilege tokens

The repository's default `GITHUB_TOKEN` is read-only. Each job declares exactly the permissions it needs; a reusable workflow can never exceed its caller's grant.

### Supply chain

- Every action is pinned to a full commit SHA with a version comment; Dependabot maintains them.
- `pnpm install --frozen-lockfile` — a resolution differing from the committed lockfile fails the build rather than entering the artifact.
- Dependency post-install scripts are **blocked by default**; `pnpm-workspace.yaml`'s `allowBuilds` is a small, reviewed allow-list.
- Every deployable build carries a `SHA256SUMS` manifest with a GitHub-signed build-provenance attestation, and the sealed archive carries a second, independent attestation.
- An SBOM (SPDX JSON) accompanies every deployable build.
- CodeQL analyses the TypeScript on PRs, milestone pushes, and weekly.
- `actionlint` is downloaded with a pinned version **and** a checksum, because it runs before any review gate.

### Artifact integrity

Artifact *names* are forgeable: any workflow in the repository can upload one called `webapp-<sha>`. Before any deploy the pipeline verifies:

1. **Provenance** — the producing run was a trusted workflow, building the expected commit, on a push/dispatch trigger, from a `milestone/*` branch. The trusted-workflow list lives in reviewed workflow code, never in a repository variable (a mutable setting would let anyone with variables-write extend the trust boundary).
2. **Archive digest** — sha256 pinned from a marker on the provenance-verified run.
3. **Attestation** — `gh attestation verify` against this repository's `_package.yml` as signer.
4. **Per-file manifest** — `sha256sum -c` over every extracted file.
5. **Metadata agreement** — the package's own claim about its label, commit, and branch must match what the promotion path resolved independently.

Production additionally requires that the commit is an ancestor of `main` and that a `build/stg/<label>` tag proves staging validated it.

A failure at any gate is a hard stop with recovery instructions. **There is no build job on any promotion path**, so a compromised or missing artifact can never be papered over by rebuilding.

### Deploy-time mutation

Exactly one file — `runtime-config.js` — is written at deploy time, after the artifact's checksums are verified. The step then re-verifies and refuses unless precisely one file differs and it is that file. Configuration values are rendered with `jq`, so they cannot inject JavaScript.

### Injection safety

Workflow inputs reach shell through `env:`, never by interpolation into a script body. Build labels are charset-restricted because they become artifact names and git tags. Generated JavaScript and JSON are produced by `JSON.stringify` and `jq --arg` respectively. There are tests for the injection cases.

### Deployment integrity

Deployment tags (`build/<env>/<label>`) are immutable — a deploy whose tag already points at a different commit fails rather than moving it. Deploys to an environment serialize via concurrency groups, and a scheduled audit catches production runs that were silently superseded while queued.

## Known trade-offs

- **Artifact retention (90 days)** bounds rollback-by-label. Beyond it, a rollback requires rebuilding the tagged commit through a milestone branch.
- **`runtime-config.js` is public.** It is served to every browser. Anything that must stay private belongs behind a backend or a token broker, never in a frontend bundle or its configuration.
- **Self-hosted runners** execute deploys. Isolate the production runner and give it a distinct label (`runner-labels`) so prod deploys cannot run on shared hardware.
