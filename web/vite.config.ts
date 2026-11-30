import react from '@vitejs/plugin-react';
import { defineConfig } from 'vite';

export default defineConfig({
  plugins: [react()],
  resolve: {
    // @photonix/ultimate được link từ thư mục ../photonix và có bản React riêng trong
    // node_modules của nó — ép dùng chung một bản React.
    dedupe: ['react', 'react-dom', 'react/jsx-runtime'],
  },
  server: {
    port: 5177,
    proxy: { '/api': 'http://127.0.0.1:4377' },
  },
  build: { outDir: 'dist', chunkSizeWarningLimit: 4000 },
});
