# Runtime Configuration — how "build once, deploy many" is achieved

A React bundle is compiled, not interpreted. Anything read from `import.meta.env` at build time is **inlined into the JavaScript**, so a build that knows which environment it is for produces different bytes per environment — and "the exact artifact QA tested" stops being a thing that exists.

This document explains the problem concretely, the smallest fix, and how the pipeline keeps the fix honest.

## The problem, in a real codebase

A typical Vite frontend does this:

```ts
// vite.config.ts
export default defineConfig(({ mode }) => ({
  envDir: join(process.cwd(), 'configs', 'env'),
  envPrefix: ['PUBLIC_'],
  build: { outDir: `./dist/${mode}` },
}));
```

```yaml
# in CI
- run: pnpm build --mode development   # reads configs/env/.env.development
```

with `configs/env/.env.<mode>` files holding the API base URI, the Okta issuer and client ID, the App Insights connection string, log levels, and so on.

Consequences:

- `pnpm build --mode development`, `--mode staging`, and `--mode production` produce **three different bundles** from one commit. There is no single artifact to promote.
- STG tests bytes that PROD will never run. The most valuable property of a promotion pipeline — that production runs exactly what staging validated — is unavailable.
- Any secret injected before the build (an `.env.*.local` written from a CI secret, say) is **compiled into a public JavaScript file**. It is not a secret; it is a published string with extra steps.

The same applies to `REACT_APP_*` (Create React App) and `NEXT_PUBLIC_*` (Next.js): all three are build-time inlining mechanisms.

## The fix: one file

Almost every app funnels these values through a single module — a config object, or a schema validation of `import.meta.env`. That module is the only thing that changes.

**Before:**

```ts
const parsed = ENV.safeParse(import.meta.env);
```

**After:**

```ts
const runtime = (globalThis as any).__RUNTIME_CONFIG__ ?? {};
const parsed = ENV.safeParse({ ...import.meta.env, ...runtime });
```

plus one line in `index.html`, before the module bundle:

```html
<script src="/runtime-config.js"></script>
<script type="module" src="/src/main.tsx"></script>
```

Your schema, your variable names, and every call site stay exactly as they are. Runtime values win over build-time ones, so the migration can be incremental: move variables into `runtime-config.js` one at a time and delete the `.env` entries as you go.

This template's implementation is [`src/lib/env/index.ts`](../src/lib/env/index.ts), with the merge precedence covered by tests in `src/lib/env/env.test.ts`.

## Why `.js` and not `config.json`

The SPA rewrite in `public/web.config` sends anything that is not a known static extension to `index.html` so client-side routing survives a hard refresh:

```xml
<match url="^(?!.*(\.css|\.ico|\.js|\.map|\.json|…)).*$" />
```

If `.json` is not in that exclusion list — and in the common version of this file it is not — then `GET /config.json` returns **the HTML shell with a 200 status**. `JSON.parse` then fails on `<!doctype html>` at startup, in the deployed environment only, in a way that looks nothing like a routing problem.

`runtime-config.js` avoids the trap entirely, and has two further advantages: it is a classic script, so it is guaranteed to have executed before any module code runs (no `fetch`/`await` before first render, no loading state), and it needs no error handling for a failed request.

The same reasoning applies to the build identity: this template serves **`build-info.js`**, not `build-info.json`.

## How the pipeline keeps it honest

Three mechanisms, because a convention that is not enforced decays:

**1. The build refuses to produce an environment-specific artifact.** `_build.yml`'s "Verify the build is environment-agnostic" step fails if `dist/runtime-config.js` or `dist/build-info.js` is missing, or if the build identity does not carry the label CI asked for. `vite.config.ts` has no `mode` handling and no `envPrefix` — reintroducing either is a visible, reviewable change.

**2. The deploy may change exactly one file, and proves it.** `apply_runtime_config` (in `.github/scripts/verify-artifact.sh`) runs *after* the artifact's checksums have been verified:

```mermaid
flowchart LR
    A[download package] --> B[verify sha256<br/>of the archive]
    B --> C[verify attestation]
    C --> D["sha256sum -c<br/>every file"]
    D --> E[write runtime-config.js<br/>from RUNTIME_CONFIG_JSON]
    E --> F{"sha256sum -c again:<br/>exactly 1 file differs,<br/>and it is runtime-config.js?"}
    F -->|yes| G[deploy]
    F -->|no| H[refuse]
```

If a future change ever started rewriting something else — an injected script tag, a patched asset — the deploy fails instead of shipping quietly. `verify-artifact.test.sh` covers the tampering cases.

**3. Values are rendered as data, never concatenated into code.** The file is written with `jq`, so a configuration value cannot inject JavaScript. There is a test for that too.

## Setting the configuration

Each GitHub environment carries a `RUNTIME_CONFIG_JSON` **variable** (Settings → Environments → dev/stg/prod → Variables) holding a JSON object:

```json
{
  "PUBLIC_ENVIRONMENT_NAME": "stg",
  "PUBLIC_API_BASE_URL": "https://api-stg.example.com/base-api/",
  "PUBLIC_LOG_LEVEL": "warn"
}
```

The deploy writes it as:

```js
// Written by .github/workflows/_deploy.yml at deploy time — do not edit in place.
window.__RUNTIME_CONFIG__ = {"PUBLIC_ENVIRONMENT_NAME":"stg", ...};
```

Rules:

- **Public values only.** This file is served to every browser. It is the right place for an API base URL, an Okta issuer, an OIDC *client* ID, a log level, or a feature flag — and the wrong place for anything that must stay private.
- **A missing or invalid value fails the app loudly**, with a message naming `RUNTIME_CONFIG_JSON`, rather than silently falling back to a default that points at the wrong backend.
- **Unknown keys are ignored**, so you can add a key to the environments before the code that reads it ships.
- **Changing configuration is a deploy**, not an edit. Re-run the deploy for that environment; editing the file in place on the App Service will be overwritten and is invisible to the audit trail.

## What cannot move to runtime config

Anything the bundler must know at build time: the base public path, chunking, and compile-time feature flags that exist to remove code from the bundle. These are genuinely build-time concerns, and they must be **identical across environments** for build-once to hold.

If you find yourself wanting a build-time flag to differ per environment, that is the signal to make it a runtime flag instead.

## Secrets in the frontend

If a value must not be public, it cannot live in a frontend bundle *or* in `runtime-config.js` — both are downloadable by any visitor. The options, in order of preference:

1. **Don't send it to the browser.** Have a backend endpoint perform the privileged call.
2. **Broker a short-lived token.** The client authenticates (Okta/AAD), and an endpoint exchanges that identity for a scoped, expiring token.
3. **Use a managed identity** on a backend service for keyed Azure services (Maps, Storage).

A key baked into a bundle is a published key. Rotating it means a rebuild and a redeploy — and every copy already downloaded keeps working until it is revoked at the source.

## Porting checklist

- [ ] Find the module that reads `import.meta.env` / `process.env.REACT_APP_*` / `process.env.NEXT_PUBLIC_*`
- [ ] Merge a runtime overlay into it (one line) and keep the existing schema
- [ ] Add `<script src="/runtime-config.js"></script>` to `index.html` before the bundle
- [ ] Ship a `public/runtime-config.js` with local-development defaults
- [ ] Remove `envPrefix` / `envDir` / `--mode` selection from the build; output to a single `dist/`
- [ ] Delete the per-environment `.env.<mode>` files, moving their values into each environment's `RUNTIME_CONFIG_JSON`
- [ ] Move any injected secret to a backend or token broker
- [ ] Confirm one `pnpm build` with no environment input produces the artifact all three environments run
