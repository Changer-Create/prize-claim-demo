import { defineConfig } from 'vite'
import vue from '@vitejs/plugin-vue'
import Components from 'unplugin-vue-components/vite'
import { ElementPlusResolver } from 'unplugin-vue-components/resolvers'

export default defineConfig({
  root: 'web',
  base: '/prize-claim-demo/system/',
  plugins: [vue(), Components({ dts:false, dirs:[], resolvers:[ElementPlusResolver({importStyle:'css'})] })],
  server: { host: '127.0.0.1', port: 5173 },
  preview: { host: '127.0.0.1' },
  build: {
    outDir: '../dist',
    emptyOutDir: true,
    sourcemap: false,
    rollupOptions: {
      output: {
        chunkFileNames: 'assets/chunk-[name]-[hash].js',
        manualChunks(id) {
          if (id.includes('commonjsHelpers')) return 'interop'
          if (id.includes('/jsqr/')) return 'scanner'
        }
      }
    }
  }
})
