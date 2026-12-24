// Fails when a first visit would download too much. Counts everything the app
// can load, compressed, since the rest follows as soon as the page is shown.
import { readdirSync, statSync } from 'node:fs'

const limit = 100 * 1024
const dir = new URL('../internal/web/dist/assets/', import.meta.url)
let total = 0
for (const name of readdirSync(dir)) {
  if (!/\.(js|css|woff2)$/.test(name) || name.includes('latin-ext')) continue // that font only loads for text that needs it
  const at = new URL(name, dir)
  total += statSync(/woff2$/.test(name) ? at : new URL(at + '.br')).size
}
console.log(`download size: ${(total / 1024).toFixed(1)} KB of ${limit / 1024} KB`)
if (total > limit) process.exit(1)
