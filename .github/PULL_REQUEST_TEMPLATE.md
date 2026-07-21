<!--
Feature work targets a milestone branch:  feature/* → milestone/<name>
A milestone ships when its branch merges to main (merge commit required).
There is no develop, release, hotfix, or support branch — see
docs/milestone-strategy.md.
-->

## What changed

<!-- One or two sentences. Link the issue/work item. -->

## Why

<!-- The problem this solves, not a restatement of the diff. -->

## How to verify

<!-- Steps a reviewer can follow. For pipeline changes, name the workflow run
     or the .github/scripts/*.test.sh suite that covers it. -->

## Checklist

- [ ] Targets a `milestone/*` branch (or `main`, from a `milestone/*` branch)
- [ ] `pnpm lint`, `pnpm typecheck`, `pnpm test`, `pnpm build` pass locally
- [ ] `pnpm-lock.yaml` is committed if dependencies changed (CI restores `--frozen-lockfile`)
- [ ] New/changed workflow shell has a case in `.github/scripts/*.test.sh`
- [ ] New actions are pinned to a full commit SHA with a `# vX.Y.Z` comment
- [ ] Workflow inputs reach shell via `env:`, never interpolated into the script body
- [ ] No environment-specific value was added to the build (build once, deploy many — see `docs/runtime-configuration.md`)
