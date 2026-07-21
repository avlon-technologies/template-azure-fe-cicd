import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import react from '@vitejs/plugin-react-swc';
import { defineConfig } from 'vite';

const __dirname = dirname(fileURLToPath(import.meta.url));

// Build once, deploy many.
//
// There is deliberately NO `mode`-dependent behaviour and no envDir/envPrefix
// here. Every environment-specific value reaches the app at *runtime* through
// /runtime-config.js (see docs/runtime-configuration.md), so `pnpm build`
// produces one artifact that dev, stg, and prod all receive byte-for-byte.
//
// Adding `envPrefix` or a `--mode`-selected .env file back would silently
// re-break that guarantee: the value would be inlined into the bundle and the
// same commit would produce different bytes per environment.
export default defineConfig({
  plugins: [react()],
  build: {
    // Single output directory — one build, one artifact. (A `dist/<mode>`
    // layout only makes sense when you build per environment, which this
    // pipeline never does.)
    outDir: 'dist',
    // Deterministic-ish output helps when comparing artifacts across runs.
    sourcemap: true,
  },
  resolve: {
    alias: {
      '~': resolve(__dirname, 'src'),
    },
  },
});
