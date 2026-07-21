# Operations Manual

The operator's runbook: shipping a milestone, promoting, rolling back, and diagnosing failures.

## Environments

| Environment | Deployed by | Trigger | Approval | Blue/green | Tagged |
|---|---|---|---|---|---|
| **dev** | `on-milestone.yml` | every push to `milestone/*` | none | no | no |
| **stg** | `promote-staging.yml` | manual dispatch | optional | no | `build/stg/<label>` |
| **prod** | `on-main.yml` | merge to `main` | **required reviewers** | yes (slot swap) | `build/prod/<label>` |

All three run the **same package**. Only `runtime-config.js` differs.

## Daily work

```sh
# Start a milestone (cut from main)
git checkout main && git pull
git checkout -b milestone/2026.07 && git push -u origin milestone/2026.07

# Feature work targets the milestone
git checkout -b feature/search
# … commit …
gh pr create --base milestone/2026.07
```

Merging the feature PR pushes the milestone branch, which builds, packages, and deploys to DEV automatically.

## Promote to STG

```sh
gh workflow run promote-staging.yml -f milestone-branch=milestone/2026.07

# Or promote a specific commit on that branch rather than its HEAD
gh workflow run promote-staging.yml \
  -f milestone-branch=milestone/2026.07 \
  -f commit=<sha>
```

This never builds. It locates the package DEV has been running, verifies its provenance, deploys those exact bytes, smoke tests them, and tags `build/stg/<label>`.

Confirm what landed by opening `https://<stg-site>/build-info.js` — the label there must match the run summary.

## Ship to PROD

Open a PR from the milestone branch into `main` and merge it **with a merge commit**.

```sh
gh pr create --base main --head milestone/2026.07 --title "Milestone 2026.07"
gh pr merge --merge   # NOT --squash, NOT --rebase
```

`on-main.yml` then runs the four gates (see [milestone-strategy.md](milestone-strategy.md#prod--merge-to-main)), waits for the prod environment's reviewers, deploys blue/green, tags `build/prod/<label>`, and creates a GitHub Release.

Delete the milestone branch after the merge. Cut the next one from `main`.

## Roll back

**Fastest — swap the slots back.** After a successful swap, the previous release is sitting in the staging slot:

```sh
az webapp deployment slot swap -n <app> -g <rg> --slot staging
```

Seconds, no pipeline. Do this first during an incident, then decide what to ship next.

**Audited — redeploy a known-good label:**

```sh
gh workflow run on-main.yml --ref main -f label=ms-2026.07.41
```

Re-runs every gate against the older package and deploys it blue/green. Requires the package to be within its 90-day retention window. This is the right choice when you want the deployment tags and the audit trail to reflect what is actually running.

**Fix forward** — a new milestone branch through the normal path. Correct when the fault is understood and small.

## Urgent production fixes

There is no `hotfix/*` branch. Cut a short-lived milestone from `main`:

```sh
git checkout main && git pull
git checkout -b milestone/hotfix-login
# … fix, PR into the milestone branch, DEV verifies …
gh workflow run promote-staging.yml -f milestone-branch=milestone/hotfix-login
# … verify STG, then PR into main and merge …
```

Identical path, identical guarantees. A fix made under pressure is the change most likely to need validation, so it does not get to skip it.

## Reading a deploy

Every deploy writes a summary card:

| Field | What it tells you |
|---|---|
| Package sha256 | the archive that shipped — identical across dev/stg/prod for one commit |
| Runtime config sha256 | which environment's configuration was applied |
| Auth | `oidc` (intended) or `publish-profile` (fallback in use) |
| Build info URL | fetch it to confirm what is serving right now |

## Deployment tags

```
build/stg/<label>     written after a green STG smoke test — PROD gate 3 reads this
build/prod/<label>    written after a green PROD deploy
release/<label>       the GitHub Release
```

Tags are **immutable**. If a tag already points at a different commit the deploy fails rather than moving it — a label collision means something is wrong upstream, not that history should be rewritten.

## The reconciliation audit

`reconcile-releases.yml` runs on weekday mornings. It catches a specific silent failure: when several milestones merge in quick succession, the `deploy-prod` concurrency group keeps only the newest *queued* run, so an intermediate milestone can be merged to `main` with its production run cancelled — no deploy, no Release, and no notification.

The audit walks recent `main` merges and fails when a merged milestone's head has neither a `build/prod/*` tag nor a Release, with the recovery command in the run summary. Set `DEPLOY_ALERT_WEBHOOK` so it reaches a human.

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| Deploy job queues forever | no self-hosted runner with the required labels | register/start the runner (`getting-started.md` step 4) |
| `AADSTS70021: No matching federated identity record` | credential subject ≠ `repo:<owner>/<repo>:environment:<env>` | compare against `show-oidc-token.yml` output |
| `No deploy credential for '<env>'` | neither `AZURE_CLIENT_ID` nor publish profile set | set the environment variable |
| `No runtime configuration supplied` | `RUNTIME_CONFIG_JSON` unset on that environment | set it (JSON object) |
| `RUNTIME_CONFIG_JSON is not a JSON object` | value is a string, array, or malformed | fix the variable |
| `slot-swap needs the Azure CLI, which needs OIDC` | prod is on the publish-profile fallback | provision the federated credential, or set `slot-swap: false` and accept no blue/green |
| `slot-swap is enabled but STAGING_SLOT is not set` | no staging slot | create the slot and set the variable |
| `Expected exactly 1 file to differ from the manifest` | something other than `runtime-config.js` was modified after verification | treat as a supply-chain event; inspect the listed files |
| `Package digest mismatch` | the archive is not the one the markers recorded | do not retry blindly — investigate which run uploaded it |
| `gh attestation verify` fails | the package was not built by this repo's `_package.yml` | as above; check the warnings from the provenance step |
| `No build/stg/* tag points at <sha>` | the milestone was never promoted to STG, or STG failed | run `promote-staging.yml`, verify, re-run |
| `The staging tag on <sha> is 'build/stg/X' but this package is labelled 'Y'` | a newer commit was staged than the one merged | promote the commit you intend to ship |
| `Commit <sha> is not contained in main` | rollback target is no longer in main's history | pick a label that is |
| `is not a merge commit` on a push to main | the PR was squashed or rebased | set `main` to merge-commits-only; re-merge the milestone |
| `No unexpired package for <sha>` | 90-day retention expired, or the milestone build never ran | push to the milestone branch to rebuild, re-validate through STG |
| `Artifact(s) named webapp-<sha> exist, but none was produced by…` | provenance check rejected every candidate | **investigate before retrying** — read the `::warning::` lines naming the uploading runs |
| Smoke test: `reports build '<old>' , want '<new>'` | swap didn't take effect, or `index.html` is cached | check `web.config` cache rules; confirm the swap ran |
| Smoke test: `not ready yet` ×15 | runner cannot reach the site, or the site is down | check IP restrictions and `SITE_URL` |
| `startup_failure`, no logs | caller granted fewer permissions than the called workflow requests | compare the `permissions:` block against the reusable workflow's job |
| `ERR_PNPM_OUTDATED_LOCKFILE` | `pnpm-lock.yaml` drifted from `package.json` | run `pnpm install` locally and commit the lockfile |
| `Ignored build scripts` | a new dependency needs a post-install script | add it to `allowBuilds` in `pnpm-workspace.yaml` — a supply-chain decision, review it |

## When a provenance check fails

Treat it as a security event until proven otherwise. The check exists because artifact *names* are forgeable: any workflow in the repository can upload one called `webapp-<sha>`.

1. Read the `::warning::` lines — each names the run that uploaded a rejected artifact and why it was rejected.
2. Open those runs. A rejected artifact from an unexpected workflow means someone added a workflow that uploads artifacts under the promotion naming scheme.
3. Only after that, push to the milestone branch to produce a fresh package and re-validate it through STG.

Never "fix" this by widening the trusted-workflow list to make the error go away.
