import fs from 'node:fs';
import { defineConfig } from 'vite';
import react from '@vitejs/plugin-react';

const pkg = JSON.parse(
  fs.readFileSync(new URL('./package.json', import.meta.url), 'utf8'),
) as { version: string };

export default defineConfig({
  base: './',
  plugins: [react()],
  define: {
    __NETPULSE_VERSION__: JSON.stringify(`v${pkg.version}`),
  },
  clearScreen: false,
  server: {
    host: '127.0.0.1',
    port: 4173,
    strictPort: true,
  },
  build: {
    target: ['es2021', 'chrome105', 'safari15'],
    sourcemap: false,
    rollupOptions: {
      output: {
        manualChunks: {
          react: ['react', 'react-dom'],
          dnd: ['@dnd-kit/core', '@dnd-kit/sortable', '@dnd-kit/modifiers', '@dnd-kit/utilities'],
          'ui-overlay': ['@floating-ui/react', 'sonner', 'cmdk'],
          icons: ['lucide-react'],
          table: ['@tanstack/react-table'],
          datepicker: ['react-day-picker'],
          codemirror: [
            '@codemirror/state',
            '@codemirror/view',
            '@codemirror/commands',
            '@codemirror/search',
            '@codemirror/language',
            '@lezer/highlight',
          ],
          xterm: ['@xterm/xterm', '@xterm/addon-fit'],
        },
      },
    },
  },
});
