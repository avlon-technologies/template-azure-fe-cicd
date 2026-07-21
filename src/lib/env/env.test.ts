import { describe, expect, it } from 'vitest';
import { resolveEnv } from '~/lib/env';

// These tests guard the build-once/deploy-many contract itself: if runtime
// config ever stopped overriding build-time values, every environment would
// silently serve the defaults compiled into the bundle.
describe('resolveEnv', () => {
  it('applies defaults when nothing is supplied', () => {
    const env = resolveEnv({}, {});
    expect(env.PUBLIC_ENVIRONMENT_NAME).toBe('local');
    expect(env.PUBLIC_API_BASE_URL).toBe('/base-api');
    expect(env.PUBLIC_LOG_LEVEL).toBe('info');
  });

  it('lets runtime configuration win over build-time values', () => {
    const env = resolveEnv(
      { PUBLIC_API_BASE_URL: 'https://baked-in.example.com', PUBLIC_ENVIRONMENT_NAME: 'baked' },
      { PUBLIC_API_BASE_URL: 'https://prod.example.com', PUBLIC_ENVIRONMENT_NAME: 'prod' },
    );
    expect(env.PUBLIC_API_BASE_URL).toBe('https://prod.example.com');
    expect(env.PUBLIC_ENVIRONMENT_NAME).toBe('prod');
  });

  it('ignores unknown runtime keys instead of failing the app', () => {
    const env = resolveEnv({}, { SOMETHING_ELSE: 'value', PUBLIC_LOG_LEVEL: 'warn' });
    expect(env.PUBLIC_LOG_LEVEL).toBe('warn');
    expect(env).not.toHaveProperty('SOMETHING_ELSE');
  });

  it('fails loudly, and actionably, on an invalid value', () => {
    expect(() => resolveEnv({}, { PUBLIC_LOG_LEVEL: 'verbose' })).toThrow(/RUNTIME_CONFIG_JSON/);
  });
});
