import { defineConfig } from 'vite'
import solid from 'vite-plugin-solid'

// The Go server embeds the result.
export default defineConfig({
  plugins: [solid({ include: /src\/solid\// })],
  build: { outDir: '../internal/web/dist', emptyOutDir: true, target: 'es2023', assetsInlineLimit: 0, modulePreload: { polyfill: false } },
  server: { proxy: { '^/(api|auth|oauth|mcp|files|\\.well-known)(/|$)': { target: process.env.BOARDIE_SERVER ?? 'http://127.0.0.1:8090', changeOrigin: false } } },
})
