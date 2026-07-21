// Reads the build identity stamped into the artifact by
// scripts/write-build-info.mjs and served as /build-info.js.
//
// The same values the post-deploy smoke test asserts over HTTP are what the
// About panel renders, so "what the pipeline thinks it deployed" and "what a
// human sees in the running app" cannot disagree.

export type BuildInfo = {
  label: string;
  commit: string;
  branch: string;
  runId: string;
  builtAt: string;
};

declare global {
  interface Window {
    __BUILD_INFO__?: Partial<BuildInfo>;
  }
}

const UNKNOWN: BuildInfo = {
  label: 'unknown',
  commit: 'unknown',
  branch: 'unknown',
  runId: '',
  builtAt: '',
};

/**
 * Never throws: a missing or truncated build-info.js must not white-screen the
 * app. An "unknown" label is a visible signal that something is wrong with the
 * deployed artifact, and the smoke test fails on it independently.
 */
export const readBuildInfo = (): BuildInfo => {
  const raw = typeof window === 'undefined' ? undefined : window.__BUILD_INFO__;
  return { ...UNKNOWN, ...(raw ?? {}) };
};

/** Short commit for display; the full sha stays available for copy/paste. */
export const shortCommit = (commit: string): string =>
  commit === 'unknown' || commit.length <= 7 ? commit : commit.slice(0, 7);
