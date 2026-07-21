# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this repo is

A CI/CD pipeline template: a minimal Vite 7 + React 19 + TypeScript SPA deployed to Azure App Service (Windows/IIS) via GitHub Actions, using a **milestone release strategy** (`feature/*` → `milestone/*` → `main`; no develop, release, hotfix, support, or environment branches). The application is deliberately trivial — the pipeline is the product.

## Build and test commands (as run by CI)

```sh
pnpm install --frozen-lockfile
pnpm lint          # biome ci src scripts
pnpm typecheck     # tsc -b
pnpm test          # vitest run
pnpm build         # tsc -b && vite build && node scripts/write-build-info.mjs
```

`_build.yml` calls exactly those four script names. Dependencies are locked (`pnpm-lock.yaml` + `--frozen-lockfile`); after changing a dependency, run `pnpm install` and commit the lockfile. Dependency post-install scripts are blocked by default — `pnpm-workspace.yaml`'s `allowBuilds` is the reviewed allow-list.

Run the pipeline's own tests with `bash .github/scripts/<suite>.test.sh` (needs Python with PyYAML).

## The two contracts that must not be broken

**1. Build once, deploy many.** `vite.config.ts` has no `mode` handling, no `envPrefix`, and no `envDir`. Environment-specific values enter the app *only* through `/runtime-config.js` → `window.__RUNTIME_CONFIG__`, merged over `import.meta.env` in `src/lib/env/index.ts` (runtime wins). One `pnpm build` produces the artifact dev, stg, and prod all receive byte-for-byte.

`_deploy.yml` overwrites exactly one file (`runtime-config.js`) from the environment's `RUNTIME_CONFIG_JSON` variable, after verifying the manifest, and then asserts that precisely one file differs and that it is that file. Reintroducing a build-time environment variable breaks the whole promotion model — `_build.yml`'s "Verify the build is environment-agnostic" step exists to catch it. See `docs/runtime-configuration.md`.

**2. The smoke-test contract.** `.github/scripts/smoke-test.sh` asserts `GET /` contains `id="root"` **and** `GET /build-info.js` reports a `label` exactly equal to the deployed build label. `scripts/write-build-info.mjs` writes that file after `vite build` and *before* the manifest is computed, so the build identity is covered by checksums and the attestation. Both files are `.js` on purpose: the IIS SPA rewrite in `public/web.config` swallows `.json` (it is not in the exclusion list), so a `config.json` would silently return the HTML shell.

## Workflow architecture

Three reusable workflows (prefixed `_`) implement mechanism; branch-triggered entry workflows implement policy.

- **`_build.yml`** — Node/pnpm setup (pnpm installed via pinned `npm i -g`, not a third-party action), cached pnpm store, `--frozen-lockfile` install, lint, typecheck, test, `pnpm build`, environment-agnostic verification, `SHA256SUMS` over every file in `dist/`, build-provenance attestation on the manifest (`attest: true`), SBOM, artifact upload, and for promotable builds a `<artifact>.label.<label>` **marker artifact** whose *name* records the stamped label. Declares **no job-level permissions** — it inherits the caller's grant, so fork PRs (which can never get `id-token: write`) still work. Optional `npm-token` secret for a private registry; the emptiness check is in the script, not `if:`, because the `secrets` context is unavailable in step conditions.
- **`_package.yml`** — downloads the tested `dist/`, re-verifies its manifest, writes `metadata.json` (schemaVersion, label, commit, branch, repo, run, manifest sha, file count — all via `jq --arg`, never interpolated), and seals `metadata.json` + `site/` into a **reproducible** `.tar.gz` (`--sort=name --mtime='UTC 1970-01-01' --owner=0 --group=0 --numeric-owner --format=gnu`). Outputs the archive's sha256, attests provenance over the archive, and uploads a `<artifact>.sha256.<hex>` marker. This replaces the source template's container-image digest: the archive sha256 is what every deploy pins.
- **`_deploy.yml`** — four integrity gates before any Azure call: verify the archive sha256 against the marker-resolved digest; `gh attestation verify` against this repo's `_package.yml` as signer; unseal and `sha256sum -c` the manifest; validate `metadata.json` against the label/commit the promotion path resolved independently (plus a `milestone/` branch assertion when `milestone-only: true`). Then OIDC login (`azure/login` when the environment sets `AZURE_CLIENT_ID`; otherwise the publish-profile fallback secret), apply runtime config with the single-file assertion, `azure/webapps-deploy`, smoke test, and — with `slot-swap: true` — stage to `STAGING_SLOT`, smoke test the slot hostname, `az webapp deployment slot swap`, smoke test live, and **swap back if the post-swap test fails**. Writes a summary card (package digest, runtime-config hash, auth mode), tags `build/<env>/<label>` (immutable — an existing tag at a different commit fails the deploy), and notifies `DEPLOY_ALERT_WEBHOOK` on failure *or cancellation* (a timeout-killed job reports cancelled, not failed). Runs on self-hosted runners (`runner-labels`, default `["self-hosted"]`; needs `az`, `gh`, `curl`, `jq`, `tar`).
- **`on-pr.yml`** — the required checks (`build / Build & Test`), actionlint + shellcheck (pinned and checksum-verified), a standalone shellcheck pass over `.github/scripts/*.sh`, the workflow-script suites, and the `guard-main-source` job enforcing that PRs into `main` come from `milestone/<name>` with a label-safe name.
- **`on-milestone.yml`** — push to `milestone/**`: derives `ms-<name>.<commit-height>` (needs `fetch-depth: 0`; charset-restricted), builds with a commit-keyed artifact name (`webapp-<sha>`, 90-day retention), packages, deploys to **dev**. Not tagged — dev is disposable.
- **`promote-staging.yml`** — dispatch with `milestone-branch` (+ optional `commit`). Resolves and validates the commit is on that branch, runs the provenance check, reads label/digest from markers, deploys to **stg**, tags `build/stg/<label>`. **Contains no build or package job** — rebuilding is structurally impossible, not conditionally skipped, and `locate-artifact.test.sh` asserts that.
- **`on-main.yml`** — push to `main` (or dispatch with `label` to roll back). Four gates: (1) provenance + `milestone/` branch prefix, (2) `git merge-base --is-ancestor` proving the commit is in main, (3) a `build/stg/<label>` tag on that commit whose label matches, (4) digest/attestation/manifest inside `_deploy.yml`. Candidate = the merge commit's **second parent**, so `main` must allow merge commits only; a non-merge push is a hard error, never a rebuild. Then blue/green deploy, `build/prod/<label>` tag, and a `release/<label>` GitHub Release (push only).
- **`reconcile-releases.yml`** — scheduled audit for the superseded-run failure mode (the `deploy-prod` concurrency group keeps only the newest queued run, so an intermediate milestone can be merged with its prod run cancelled and nobody told).

Pipeline behavior also depends on repo settings outside these files: rulesets, read-only default token, the `AZURE_TENANT_ID`/`AZURE_SUBSCRIPTION_ID` repo variables, the per-environment `AZURE_CLIENT_ID`/`APP_SERVICE_NAME`/`RESOURCE_GROUP`/`RUNTIME_CONFIG_JSON` variables (optional: `SLOT_NAME`, `STAGING_SLOT`, `SITE_URL`, `DEPLOY_ALERT_WEBHOOK`), a registered **self-hosted deploy runner** (deploys queue forever without one), and required reviewers + a `main`-only branch policy on prod. Publish-profile fallback secrets are **repository** secrets (`AZURE_PUBLISH_PROFILE_<ENV>`), because the jobs that call reusable workflows declare no environment and cannot read environment secrets.

**Gotcha:** jobs downstream of a skipped job need explicit `!failure() && !cancelled()` conditions — an implicit `success()` is false when any ancestor was skipped.

## Shared scripts and their tests

`.github/scripts/` holds the security controls, sourced by workflow steps and tested independently (187 assertions across 10 suites):

- `find-verified-artifact.sh` — the promotion trust anchor. Artifact *names* are forgeable, so it accepts only artifacts whose producing run is a **trusted workflow path** (passed by each caller in workflow code — never a repo variable, which would make the trust boundary mutable), building the **expected commit**, on a **push/dispatch** trigger, and — with the optional 4th argument — on a branch with the required **prefix**. Renaming an entry workflow requires updating the callers' lists (`customization.md` §4).
- `run-markers.sh` — reads values out of artifact names by prefix.
- `verify-artifact.sh` — `verify_package_digest`, `verify_manifest`, `validate_metadata`, `apply_runtime_config` (with the single-file assertion; values rendered by `jq`, never concatenated into JS).
- `smoke-test.sh` — the shell + label assertions, with retries for cold starts. Parses `build-info.js` with a line-wise regex, never by executing it.
- `test-lib.sh` — `extract_step` pulls a step's `run:` block out of the workflow YAML **at test time**, so coverage cannot drift from the code CI runs. This makes step *names* part of the test contract.

Any non-trivial `run:` block should have a case in a `*.test.sh` suite.

## Conventions

- All actions pinned to full commit SHAs with a `# vX.Y.Z` comment; Dependabot keeps them current. Update SHA and comment together.
- Workflow inputs reach shell via `env:`, never interpolated into the script body.
- Build labels are charset-restricted (`[0-9A-Za-z.-]+`) because they become artifact names, marker names, and git tags.
- Entry workflows carry `concurrency` groups so deploys to an environment serialize (`deploy-dev`/`deploy-stg`/`deploy-prod`); `on-pr.yml` cancels superseded PR builds.
- Failure paths are hard stops with recovery instructions. Never add a rebuild fallback to a promotion path — that is the guarantee the whole template exists to provide.
