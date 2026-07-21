# Customizing the Template

Everything to change when adapting this template to your own project. Work top to bottom: application, workflows, Azure, GitHub, docs.

The pipeline's two hard contracts with the application are worth understanding first — [the runtime-config contract](#2-the-runtime-config-contract) and [the smoke-test contract](#3-the-smoke-test-contract).

## 1. Application code

| What | Where | Change to |
|---|---|---|
| Package name | `package.json` | yours |
| Node / pnpm versions | `package.json` (`engines`, `packageManager`), `node-version`/`pnpm-version` inputs in `_build.yml` | keep all of them in step |
| Build script | `package.json` `build` | must produce `dist/` **and** run `scripts/write-build-info.mjs` |
| CI script names | `package.json` `lint`, `typecheck`, `test`, `build` | `_build.yml` calls exactly these four. Rename in both places together |
| Post-install allow-list | `pnpm-workspace.yaml` (`allowBuilds`) | add packages that need install scripts — a supply-chain decision; review it |
| Runtime config schema | `src/lib/env/index.ts` | your variables. Keep the merge of `import.meta.env` + `window.__RUNTIME_CONFIG__` |
| Local config defaults | `public/runtime-config.js` | your local-development values |
| IIS config | `public/web.config` | keep the SPA rewrite and the `no-cache` rules for `index.html`, `runtime-config.js`, `build-info.js`; adjust CSP for your app |
| Sample UI | `src/App.tsx`, `src/components/AboutPanel.tsx` | replace with your app — but keep a surface that renders `window.__BUILD_INFO__` |

**Do not** add `envPrefix`, `envDir`, or `--mode` handling back into `vite.config.ts`. That is what makes the build environment-specific, and `_build.yml`'s "Verify the build is environment-agnostic" step is there to catch it.

## 2. The runtime-config contract

The artifact must contain a `runtime-config.js` at its root that assigns `window.__RUNTIME_CONFIG__`, and the app must read its configuration from that object merged over `import.meta.env`.

`_deploy.yml` overwrites exactly that file from each environment's `RUNTIME_CONFIG_JSON` variable, and asserts afterwards that nothing else in the artifact changed. Remove the file and deploys fail; add a second deploy-time mutation and deploys fail. Full rationale and a porting checklist: [runtime-configuration.md](runtime-configuration.md).

## 3. The smoke-test contract

Every deploy is verified by two assertions in `.github/scripts/smoke-test.sh` (used for both the staged-slot and post-deploy tests):

1. `GET /` returns 2xx **and** the body contains `id="root"` — proof the SPA shell is serving, not the App Service placeholder page
2. `GET /build-info.js` reports a `label` exactly equal to the deployed build label

When you replace the sample app, either:

- **Keep the contract (recommended).** Keep `scripts/write-build-info.mjs` and the `<script src="/build-info.js">` tag. If your root element is not `id="root"`, update the grep in `smoke-test.sh`.
- **Or rewrite the assertions** in `smoke-test.sh` to something your app can answer. Do not delete the label assertion casually — without it, a swap that silently didn't take effect, or a wrong-artifact deploy, reports green.

## 4. Workflow values

| What | Where | Notes |
|---|---|---|
| App Service / slot / resource group | each GitHub environment's `APP_SERVICE_NAME`, `SLOT_NAME`, `STAGING_SLOT`, `RESOURCE_GROUP` | no workflow edit needed |
| Smoke-test URL | queried from Azure at deploy time; each environment's `SITE_URL` overrides it | set `SITE_URL` for a custom domain or gateway. The **deploy runner must be able to reach whichever surface is tested** |
| Deploy runner | `runner-labels` input on `_deploy.yml` (default `["self-hosted"]`) | needs `az`, `gh`, `curl`, `jq`, `tar`. If your sites are publicly reachable and you don't use IP restrictions, `'["ubuntu-latest"]'` is a one-line change |
| Blue/green | `slot-swap: true` in `on-main.yml` | requires `STAGING_SLOT` **and** OIDC (the swap is an `az` call). dev/stg leave it false |
| Failure notifications | `DEPLOY_ALERT_WEBHOOK` environment/repo variable | optional Slack/Teams-style `{"text": …}` webhook |
| Private registry | `NPM_PACKAGES_TOKEN` secret, passed as `npm-token` by `on-pr.yml`/`on-milestone.yml`; written to `~/.npmrc` in `_build.yml` | omit entirely for public-only dependencies. Change the registry host in `_build.yml` if it isn't GitHub Packages |
| Artifact name prefix | `webapp-<sha>` in `on-milestone.yml`, `promote-staging.yml`, `on-main.yml`; `webapp-dist` default in `_build.yml` | cosmetic, but change all of them together — the `webapp-dist` default is what marks a build *non*-promotable |
| Retention | `retention-days: 90` in `on-milestone.yml` | this is your rollback-by-label window |
| Branch names | `on.push.branches` triggers, the `on-pr.yml` guard, the `milestone/` prefixes passed to `find_verified_artifact` and `milestone-only` | change all of them together, or promotion silently stops matching |
| **Trusted artifact producers** | the workflow paths passed to `find_verified_artifact` in `on-main.yml` and `promote-staging.yml` | **renaming `on-milestone.yml` must update these lists.** The provenance check refuses artifacts from unlisted workflows. Deliberately hardcoded in reviewed workflow code, never a repo variable: a mutable setting would let anyone with variables-write extend the trust boundary |
| Attestation signer | `--signer-workflow …/_package.yml` in `_deploy.yml` | if you rename `_package.yml`, update this path or every deploy fails verification |
| Concurrency groups | `deploy-dev` / `deploy-stg` / `deploy-prod` | keep — they serialize deploys per environment |
| CodeQL language | `codeql.yml` (`javascript-typescript`) | swap for other stacks |
| actionlint version | `on-pr.yml` (version **and** sha256) | update both together |

## 5. Azure resources and identities

| What | Notes |
|---|---|
| App Services | names live only in each environment's `APP_SERVICE_NAME` — no code change |
| Staging slot | required on prod for blue/green; name lives in `STAGING_SLOT` |
| Managed identities | any name; referenced only via `AZURE_CLIENT_ID` |
| Federated credential subjects | `repo:<owner>/<repo>:environment:<env>` — must reference **your** repo and match the GitHub environment names exactly |
| RBAC | `Website Contributor` per environment resource group. Widen only deliberately — per-environment scoping is the blast-radius boundary |
| Windows vs Linux | `public/web.config` is IIS-specific; on Linux, replace it with an equivalent rewrite/caching config and keep the same two rules |

Renaming the GitHub environments (`dev`/`stg`/`prod`) means updating them everywhere at once: the entry workflows' `environment:` inputs, the GitHub environment names, the federated credential subjects, the per-environment variables, and the `AZURE_PUBLISH_PROFILE_<ENV>` secret names.

## 6. Adding a test for new workflow shell

Any non-trivial `run:` block belongs in a `.github/scripts/*.test.sh` suite. The suites use `extract_step` (in `test-lib.sh`) to pull the step's script out of the workflow YAML **at test time**, so coverage cannot drift from the real code:

```bash
STEP=$(extract_step .github/workflows/on-milestone.yml prepare 'Derive label from the commit')
run_step "$STEP" REF=milestone/2026.07
check "derive: ms-<name>.<height>" "$(out_value value)" "ms-2026.07.3"
```

Note that this makes step **names** part of the test contract — renaming a step breaks its extraction, loudly, which is the intended behaviour.

## 7. Documentation

After adapting, sweep for values describing the reference deployment: environment tables in the [operations manual](operations-manual.md), repository names in [workload-identity-federation.md](workload-identity-federation.md), badge URLs and clone commands in the root [README](../README.md), and `CLAUDE.md` if you use AI-assisted tooling.

## Out of scope for this repo

Infrastructure provisioning. The pipeline requires only the resources listed in [getting-started — Step 2](getting-started.md#step-2--provision-azure-resources); provision them however your team prefers.
