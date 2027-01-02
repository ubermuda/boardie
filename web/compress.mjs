// Compresses the built files once, as small as they go, so the server never has to.
import { readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { brotliCompressSync, constants, gzipSync } from 'node:zlib'

const dir = new URL('../internal/web/dist/assets/', import.meta.url)
for (const name of readdirSync(dir)) {
  if (!/\.(js|css|svg)$/.test(name)) continue
  const data = readFileSync(new URL(name, dir))
  // Which way of writing distances is the smallest depends on the file.
  const ways = [0, 1, 2].map((n) => brotliCompressSync(data, { params: { [constants.BROTLI_PARAM_QUALITY]: 11, [constants.BROTLI_PARAM_NPOSTFIX]: n } }))
  writeFileSync(new URL(name + '.br', dir), ways.sort((a, b) => a.length - b.length)[0])
  writeFileSync(new URL(name + '.gz', dir), gzipSync(data, { level: 9 }))
}
writeFileSync(new URL('../.gitkeep', dir), '')
