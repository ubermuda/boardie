// Fails when the web app would download too much, compressed. The first screen
// is what someone waits for, so it stays as small as possible. The rest follows
// quietly once it is shown.
import { readdirSync, readFileSync, statSync } from 'node:fs'

const dist = new URL('../internal/web/dist/', import.meta.url), dir = new URL('assets/', dist)
const all = readdirSync(dir).filter((n) => /\.(js|css|woff2)$/.test(n) && !n.includes('latin-ext')) // that font only loads for text that needs it
const size = (names) => names.reduce((sum, n) => sum + statSync(new URL(/woff2$/.test(n) ? n : n + '.br', dir)).size, 0)

// What the page asks for, what those files can't start without, and the font.
const first = new Set(all.filter((n) => n.endsWith('.woff2')))
const follow = (text, pattern) => { for (const [, n] of text.matchAll(pattern)) if (!first.has(n)) { first.add(n); if (n.endsWith('.js')) follow(readFileSync(new URL(n, dir), 'utf8'), /(?:from|import)\s*["']\.\/([^"']+\.js)["']/g) } }
follow(readFileSync(new URL('index.html', dist), 'utf8'), /\/assets\/([^"']+\.(?:js|css))/g)

let over = false
// Signing in and the settings only load for who goes there.
const later = all.filter((n) => !first.has(n)), pages = later.filter((n) => n.startsWith('pages-'))
for (const [what, names, limit] of [['first screen', [...first], 70], ['the rest', later.filter((n) => !pages.includes(n)), 75], ['settings', pages, 20]]) {
  const kb = size(names) / 1024
  console.log(`download size, ${what}: ${kb.toFixed(1)} KB of ${limit} KB`)
  over ||= kb > limit
}
if (over) process.exit(1)
