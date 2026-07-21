// Runtime configuration — the seam that makes "build once, deploy many" real.
//
// THIS FILE IS A DEFAULT. It ships inside the immutable artifact (and is
// covered by SHA256SUMS and the build-provenance attestation), and
// .github/workflows/_deploy.yml overwrites it — and only it — with the target
// environment's `RUNTIME_CONFIG_JSON` variable immediately before deploying.
// The deploy step verifies the artifact's checksums BEFORE the overwrite and
// asserts afterwards that exactly one file changed and that it is this one.
//
// Rules:
//   * Public, non-secret values only. This file is served to every browser.
//     An API key here is a published API key. Use AAD / a token-broker
//     endpoint for anything that must stay private.
//   * Keys must match the Zod schema in src/lib/env/index.ts. An unknown key
//     is ignored; a missing required key fails the app fast and loudly.
//   * Never add a value here that also exists as a build-time `import.meta.env`
//     inline — runtime wins, and having two sources of truth is how drift
//     starts.
//
// Local development uses exactly these values.
window.__RUNTIME_CONFIG__ = {
  PUBLIC_ENVIRONMENT_NAME: 'local',
  PUBLIC_API_BASE_URL: '/base-api',
  PUBLIC_LOG_LEVEL: 'debug',
};
