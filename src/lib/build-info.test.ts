import { afterEach, describe, expect, it } from 'vitest';
import { readBuildInfo, shortCommit } from '~/lib/build-info';

afterEach(() => {
  window.__BUILD_INFO__ = undefined;
});

describe('readBuildInfo', () => {
  it('reads the globals build-info.js sets', () => {
    window.__BUILD_INFO__ = {
      label: 'ms-2026.07.42',
      commit: '0123456789abcdef0123456789abcdef01234567',
      branch: 'milestone/2026.07',
      runId: '99',
      builtAt: '2026-07-21T00:00:00.000Z',
    };
    expect(readBuildInfo().label).toBe('ms-2026.07.42');
    expect(readBuildInfo().branch).toBe('milestone/2026.07');
  });

  it('degrades to "unknown" rather than throwing when the file is missing', () => {
    // A white screen would hide the very problem the smoke test is trying to
    // surface; an "unknown" label is visible and still fails the smoke test.
    expect(readBuildInfo().label).toBe('unknown');
  });

  it('fills gaps when the file is present but partial', () => {
    window.__BUILD_INFO__ = { label: 'ms-demo.3' };
    const info = readBuildInfo();
    expect(info.label).toBe('ms-demo.3');
    expect(info.commit).toBe('unknown');
  });
});

describe('shortCommit', () => {
  it('shortens a full sha', () => {
    expect(shortCommit('0123456789abcdef')).toBe('0123456');
  });

  it('passes through short or unknown values untouched', () => {
    expect(shortCommit('unknown')).toBe('unknown');
    expect(shortCommit('abc')).toBe('abc');
  });
});
