import { defineConfig, type Plugin } from 'vite'

/** Leaves out what a dependency or Vite itself adds and nothing here uses. */
const lighter: Plugin = {
  name: 'lighter',
  transform(code, id) {
    // It loads what a later file needs along with it. The server's page already names those files.
    if (id.includes('vite/preload-helper')) return 'export const __vitePreload = (load) => load()'
    // Left there by DOMPurify's own build. Without these lines nothing refers to it.
    if (/dompurify.*purify\.es/.test(id) && !code.includes('new AsyncGenerator')) return { code: code.replace(/^AsyncGenerator\.prototype\[[^]*?^};$/m, ''), map: null }
  },
}

// The Go server embeds the result.
export default defineConfig({
  plugins: [lighter],
  build: { outDir: '../internal/web/dist', emptyOutDir: true, target: 'es2023', assetsInlineLimit: 0, modulePreload: false },
  server: { proxy: { '^/(api|auth|oauth|mcp|files|\\.well-known)(/|$)': { target: process.env.BOARDIE_SERVER ?? 'http://127.0.0.1:8090', changeOrigin: false } } },
})
