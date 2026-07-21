// Build metadata — PLACEHOLDER for local development.
//
// `pnpm build` regenerates this file into dist/ via
// scripts/write-build-info.mjs, stamping the CI build label, commit, branch,
// run id, and build time. It is written BEFORE the SHA256SUMS manifest is
// computed, so the deployed build identity is covered by the artifact's
// checksums and its provenance attestation.
//
// The post-deploy smoke test in _deploy.yml fetches /build-info.js and
// asserts the label matches the build it intended to deploy — that assertion
// is what turns "the deploy command returned 0" into "the right bytes are
// actually serving".
window.__BUILD_INFO__ = {
  label: '0.0.0-local',
  commit: 'local',
  branch: 'local',
  runId: '',
  builtAt: '',
};
