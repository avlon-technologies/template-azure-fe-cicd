import { z } from 'zod';

// The single seam that makes "build once, deploy many" possible.
//
// Everything environment-specific enters the app HERE, and nowhere else. The
// schema is parsed once at module load; every call site imports `env` and
// never touches `import.meta.env` or `window` directly.
//
// Two sources are merged, runtime last:
//
//   import.meta.env        build-time values that are the SAME in every
//                          environment (MODE, DEV, PROD — Vite intrinsics).
//   window.__RUNTIME_CONFIG__  per-environment values, loaded from
//                          /runtime-config.js before the bundle evaluates.
//                          _deploy.yml writes this file from the target
//                          environment's RUNTIME_CONFIG_JSON variable.
//
// Adding an environment-specific `PUBLIC_*` to a .env file consumed at build
// time would re-break the guarantee: the value gets inlined into the bundle,
// and the same commit then produces different artifacts per environment. If
// you need a new setting, add it to the schema below and to each
// environment's RUNTIME_CONFIG_JSON — not to a build-time .env.
//
// (Porting an existing app? This is the whole change: keep your schema and
// every call site, and swap only the object handed to `safeParse`. See
// docs/runtime-configuration.md.)

const ENV = z.object({
  // Which deployment this bundle is currently serving. Display/diagnostics
  // only — never branch business logic on it, or you have re-created
  // per-environment builds in a more expensive way.
  PUBLIC_ENVIRONMENT_NAME: z.string().min(1).default('local'),
  PUBLIC_API_BASE_URL: z.string().min(1).default('/base-api'),
  PUBLIC_LOG_LEVEL: z.enum(['trace', 'debug', 'info', 'warn', 'error', 'off']).default('info'),
});

export type Env = z.infer<typeof ENV>;

declare global {
  interface Window {
    __RUNTIME_CONFIG__?: Record<string, unknown>;
  }
}

/** Runtime overlay, tolerant of the script being absent (e.g. unit tests). */
export const readRuntimeConfig = (): Record<string, unknown> =>
  typeof window === 'undefined' ? {} : (window.__RUNTIME_CONFIG__ ?? {});

/**
 * Merge build-time intrinsics with the runtime overlay and validate.
 *
 * Exported (rather than inlined) so the merge precedence and the failure
 * message are directly unit-testable — this is the code path that decides
 * what a production bundle talks to.
 */
export const resolveEnv = (buildTime: Record<string, unknown>, runtime: Record<string, unknown>): Env => {
  const parsed = ENV.safeParse({ ...buildTime, ...runtime });
  if (parsed.success) {
    return parsed.data;
  }
  const issues = parsed.error.issues
    .map((issue) => `${issue.path.join('.') || '(root)'}: ${issue.message}`)
    .join('; ');
  throw new Error(
    `Invalid runtime configuration. The deployed /runtime-config.js does not satisfy the ` +
      `application's schema, so the app cannot start. Check the target environment's ` +
      `RUNTIME_CONFIG_JSON variable. Validation issues: ${issues}`,
  );
};

export const env: Env = resolveEnv(
  import.meta.env as unknown as Record<string, unknown>,
  readRuntimeConfig(),
);

export default env;
