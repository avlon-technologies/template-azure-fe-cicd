# Contributing

## Branch model

```
feature/*  →  milestone/<name>  →  main
```

- Cut `feature/*` from the milestone branch you are contributing to; PR back into it.
- Cut `milestone/<name>` from `main`. `<name>` must match `[0-9A-Za-z.-]+` — it becomes part of a build label, and therefore of artifact names and git tags.
- PRs into `main` must come from a `milestone/*` branch (enforced by the `Guard main source branch` check).
- `main` accepts **merge commits only**. Squash and rebase merges break promotion: the pipeline finds the milestone head as the merge commit's second parent.

There is no `develop`, `release/*`, `hotfix/*`, or `support/*`. An urgent fix is a short-lived milestone branch — see [docs/milestone-strategy.md](docs/milestone-strategy.md).

## Before you open a PR

```sh
pnpm lint && pnpm typecheck && pnpm test && pnpm build
```

If you changed anything under `.github/`:

```sh
for t in .github/scripts/*.test.sh; do bash "$t" || break; done
actionlint            # plus shellcheck on PATH
shellcheck -S warning -e SC2154 .github/scripts/*.sh
```

## Required checks

`build / Build & Test`, `Lint workflows`, `Test workflow scripts`, and — on `main` — `Guard main source branch`.

## Workflow conventions

These are enforced in review, and several are enforced by tests:

- **Pin actions to a full commit SHA** with a `# vX.Y.Z` comment. Update both together.
- **Pass inputs through `env:`**, never interpolate them into a script body.
- **Render data with `jq` / `JSON.stringify`**, never string concatenation, when generating JSON or JavaScript from CI values.
- **Declare least-privilege `permissions:`** per job. A called workflow can never exceed its caller's grant.
- **Add a test for new workflow shell.** Suites extract the step's `run:` block from the YAML at test time (`extract_step` in `test-lib.sh`), so renaming a step breaks its test — loudly, which is intended.
- **Never add a rebuild fallback to a promotion path.** If a package cannot be located or verified, fail with recovery instructions. A silent rebuild destroys the guarantee the template exists to provide.
- **Never widen the trusted-workflow list to make a provenance failure go away.** Investigate first — see the operations manual.
- **Never add an environment-specific value to the build.** It belongs in `RUNTIME_CONFIG_JSON`. See [docs/runtime-configuration.md](docs/runtime-configuration.md).

## Dependencies

After changing `package.json`, run `pnpm install` and commit `pnpm-lock.yaml` — CI installs `--frozen-lockfile` and fails on drift.

If a new dependency needs a post-install script, add it to `allowBuilds` in `pnpm-workspace.yaml` and say why in the PR. That is a supply-chain decision, not a build fix.

## Commit messages

Imperative mood, explaining *why*. The merge commit subject into `main` should retain the default `Merge pull request #N from <org>/milestone/<name>` form — the pipeline reads the milestone name from it for the Release title.
