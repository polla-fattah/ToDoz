import react from '@vitejs/plugin-react';
import { defineConfig } from 'vite';

// NoteDo for the web. The server serves the build at /app (see ../lib/web.dart), so every asset address starts with
// /app/. `npm run dev` runs the page on its own port and passes the API calls to a server on 127.0.0.1:18099.
export default defineConfig({
  base: '/app/',
  plugins: [react()],
  build: {
    outDir: 'dist',
    emptyOutDir: true,
    assetsInlineLimit: 0,
    sourcemap: false,
    // Two pages: the web app (/app) and the users-admin page (/admin). Both take their files from /app/assets/.
    rollupOptions: { input: { index: 'index.html', admin: 'admin.html' } },
  },
  server: {
    proxy: {
      '/api': 'http://127.0.0.1:18099',
      '/web': 'http://127.0.0.1:18099',
      '/v1': 'http://127.0.0.1:18099',
      '/admin/api': 'http://127.0.0.1:18099',
    },
  },
});
