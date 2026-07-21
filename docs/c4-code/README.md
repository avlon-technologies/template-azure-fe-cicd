# C4 — Code

How the key components are implemented. Only the parts where the *how* carries a decision worth recording.

## The runtime-config merge

[`src/lib/env/index.ts`](../../src/lib/env/index.ts)

```ts
export const resolveEnv = (buildTime, runtime): Env => {
  const parsed = ENV.safeParse({ ...buildTime, ...runtime });
  …
};
export const env = resolveEnv(import.meta.env, readRuntimeConfig());
```

Three decisions:

- **Runtime last.** Overriding a build-time value is what allows an incremental migration: move variables out of `.env` files one at a time.
- **`resolveEnv` is exported.** The merge precedence and the failure message are the difference between "production talks to the right API" and "production talks to staging", so they are directly unit-testable rather than reachable only via module side effects.
- **Failure throws with `RUNTIME_CONFIG_JSON` in the message.** The person reading that error is looking at a browser console; the message has to name the GitHub variable they need to fix.

## The build identity

[`scripts/write-build-info.mjs`](../../scripts/write-build-info.mjs)

Runs after `vite build`, and therefore **before** `_build.yml` computes `SHA256SUMS` — so the build label is covered by the manifest and, transitively, by the attestation. The label cannot be swapped without breaking checksum verification at deploy time.

```js
const body = `window.__BUILD_INFO__ = ${JSON.stringify(info, null, 2)};`;
```

`JSON.stringify`, not string concatenation: the values come from CI environment variables, and building executable JavaScript by concatenation is an injection seam. The same rule appears in `apply_runtime_config`, which uses `jq` for the identical reason.

Git lookups discard stderr and fall back to `"unknown"` — outside a checkout, git's complaint is noise, not a build failure.

## Reproducible sealing

[`.github/workflows/_package.yml`](../../.github/workflows/_package.yml)

```bash
tar --sort=name --mtime='UTC 1970-01-01' \
    --owner=0 --group=0 --numeric-owner --format=gnu \
    -czf "$PKG" metadata.json site
```

Without these flags the archive digest changes between runs because of file ordering and timestamps — which would make the digest useless as an identity. `build-package-steps.test.sh` asserts that sealing the same inputs twice yields the same digest.

## The single-file assertion

[`.github/scripts/verify-artifact.sh`](../../.github/scripts/verify-artifact.sh)

```bash
changed=$( (cd "$dir" && sha256sum -c SHA256SUMS 2>/dev/null || true) | grep ': FAILED$' | sed 's/: FAILED$//')
count=$(printf '%s' "$changed" | grep -c . || true)
[ "$count" = "1" ] || refuse
[ "$changed" = "./$RUNTIME_CONFIG_FILE" ] || refuse
```

Deploy-time mutation of the artifact is the one deliberate deviation from byte-identical deploys, so it is bounded by proof rather than by convention: the manifest is verified *before* the write, then re-verified after, and exactly one specific file may differ. Both the count and the identity are checked — one without the other would let a swap through.

## Provenance

[`.github/scripts/find-verified-artifact.sh`](../../.github/scripts/find-verified-artifact.sh)

Walks unexpired artifacts with a given name, newest first, and accepts the first whose producing run satisfies **all** of: trusted workflow path, expected head SHA, `push`/`workflow_dispatch` trigger, and (for prod) a `milestone/` branch prefix.

```bash
if [ -n "$branch_prefix" ] && [ "${run_branch#"$branch_prefix"}" = "$run_branch" ]; then
```

Prefix stripping rather than a glob or substring match: `not-a-milestone/x` must not satisfy a `milestone/` requirement. There is a test for exactly that.

The trusted-workflow list is a **function argument supplied by each caller in workflow code**, never a repository variable. A variable would move the trust anchor into a mutable setting that anyone with variables-write could extend.

## The smoke assertion

[`.github/scripts/smoke-test.sh`](../../.github/scripts/smoke-test.sh)

```bash
extract_label() { sed -n 's/.*"label"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -1; }
```

A line-wise regex, not a JS parse: the smoke test must never execute bytes fetched from a server it is in the middle of validating.

The shell check is `grep -q 'id="root"'` rather than a status code, because an App Service that is up but serving the platform's placeholder page returns 200. The label comparison is exact equality — a prefix match would let `ms-demo.30` satisfy an expectation of `ms-demo.3`.

## Deploy identity selection

[`.github/workflows/_deploy.yml`](../../.github/workflows/_deploy.yml)

```yaml
publish-profile: ${{ steps.target.outputs.auth == 'publish-profile' && secrets.publish-profile || '' }}
```

Empty on the OIDC path so `azure/webapps-deploy` uses the `azure/login` session; supplying both would be ambiguous. The "Resolve deployment target" step refuses up front when neither credential exists, and when `slot-swap` is requested without OIDC (the swap is an `az` call).

## Testing the workflows themselves

[`.github/scripts/test-lib.sh`](../../.github/scripts/test-lib.sh)

```python
wf = yaml.safe_load(open(wf_path))
for s in wf['jobs'][job]['steps']:
    if s.get('name') == step:
        sys.stdout.write(s['run'])
```

Workflow bash is **extracted from the YAML at test time**, never copied into the tests. Coverage therefore cannot drift from the code that actually runs in CI — and step names become part of the test contract, so renaming a step fails loudly rather than silently orphaning its coverage.

## Permissions

`_build.yml` declares **no** job-level `permissions:` block. A reusable workflow inherits its caller's grant and can never exceed it; declaring the union here instead would break fork PRs, which can never be granted `id-token: write`. Callers add `id-token`/`attestations` only when they pass `attest: true`.

A related trap: jobs downstream of a skipped job need explicit `!failure() && !cancelled()` conditions, because an implicit `success()` evaluates false when *any* ancestor was skipped.
