import { defineConfig } from 'vitest/config';
import path from 'node:path';

export default defineConfig({
  test: {
    globals: true,
    environment: 'node',
  },
  resolve: {
    alias: {
      '@goton/contracts-abi': path.resolve(__dirname, './packages/contracts-abi/src/index.ts'),
      '@goton/math-sdk': path.resolve(__dirname, './packages/math-sdk/src/index.ts'),
    },
  },
});
