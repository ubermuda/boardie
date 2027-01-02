// Compare the exported CDN archive and the pages that use it with the built web app.
//   node assets.mjs zig
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { mkdirSync, readdirSync, readFileSync, rmSync } from 'node:fs'
import http from 'node:http'
import { setTimeout as sleep } from 'node:timers/promises'
import { out, program, start } from './lib.mjs'

const name = process.argv[2], port = 8500, folder = out + '/run/assets'
const origin = 'http://localhost:' + port
const at = 'http://127.0.0.1:' + (port + 1)
const dist = new URL('../../internal/web/dist/', import.meta.url)
const built = (path) => readFileSync(new URL(path, dist))
const files = readdirSync(new URL('assets/', dist)).filter(f => /\.(js|css|woff2)$/.test(f)).sort().map(f => 'assets/' + f)
const sum = (algorithm, bytes) => algorithm + '-' + createHash(algorithm).update(bytes).digest('base64')
const sums = new Map(files.map(f => [f, sum('sha384', built(f))]))

rmSync(folder, { recursive: true, force: true })
mkdirSync(folder, { recursive: true })
execFileSync('tar', ['x', '-C', folder], { input: execFileSync(program(name), ['assets'], { maxBuffer: 1 << 26 }) })
assert.deepEqual(readdirSync(folder, { recursive: true }).sort(), ['_headers', 'assets', ...files])
assert.equal(readFileSync(folder + '/_headers', 'utf8'), '/assets/*\n  Access-Control-Allow-Origin: *\n  Cache-Control: public, max-age=31536000, immutable\n')
for (const f of files) assert.deepEqual(readFileSync(folder + '/' + f), built(f), f)

// Build the entire expected document from index.html, including the scripts
// a browser must be able to load later and the policy that permits them.
function page(session, cdn) {
  const font = files.find(f => f.startsWith('assets/figtree-latin-wght-normal-'))
  const pages = files.find(f => f.startsWith('assets/pages-'))
  assert(font && pages)
  const preload = `<meta property="og:image" content="${origin}/icon-maskable-512.png">` +
    `<link rel="preload" as="font" type="font/woff2" crossorigin href="/${font}">` +
    `<link rel="modulepreload" crossorigin href="/${pages}">`
  let text = built('index.html').toString().replace('<!--head-->', preload)
    // What shows before the script runs is only for who is signed in.
    .replace(/(?<=id="app">).*?<!--\/app-->/s, '')
    .replace(/id="boot">.*?<\/script>/, () => `id="boot">${JSON.stringify({ session, seq: 0 })}</script>`)
  if (cdn) {
    const integrity = Object.fromEntries(files.filter(f => f.endsWith('.js')).map(f => [at + '/' + f, sums.get(f)]))
    const imports = `<script type="importmap">${JSON.stringify({ integrity })}</script>`
    const fallback = `<script>addEventListener('error',e=>{const u=new URL(location);if((e.target.src||e.target.href||'').startsWith("${at}/")&&!u.searchParams.has('files')){u.searchParams.set('files','own');location.replace(u)}},true)</script>`
    text = text.replace('<title>', imports + fallback + '<title>')
      .replace(/="\/(assets\/[^"]+)"/g, (_, f) => `="${at}/${f}"` + (f === font ? '' : ` integrity="${sums.get(f)}"`))
  }
  const inline = (pattern) => [...text.matchAll(pattern)].map(m => `'${sum('sha256', m[1])}'`).join(' ')
  const sources = "'self'" + (cdn ? ' ' + at + '/assets/' : '')
  const policy = `default-src 'none'; script-src ${sources} ${inline(/<script(?: type="importmap")?>(.*?)<\/script>/gs)}; style-src ${sources} ${inline(/<style>(.*?)<\/style>/gs)}; font-src ${sources}; img-src 'self' data: blob:; connect-src 'self'; manifest-src 'self'; form-action 'self'; base-uri 'none'; frame-ancestors 'none'`
  return { status: 200, cache: 'no-store', policy, text }
}

let broken = false
const asked = new Set()
const there = http.createServer((q, a) => {
  if (broken) return a.writeHead(404).end()
  assert.equal(q.headers.origin, origin)
  const file = q.url.slice(1)
  assert(sums.has(file))
  asked.add(file)
  a.writeHead(200, { 'Access-Control-Allow-Origin': '*' }).end(built(file))
}).listen(port + 1, '127.0.0.1')
const s = await start(name, port, { empty: true, env: { BOARDIE_ASSETS_URL: at + '/' } })
const get = async path => {
  const r = await s.send('GET', path)
  return { status: r.status, policy: r.headers['content-security-policy'], cache: r.headers['cache-control'], text: r.text }
}
async function waitFor(cdn) {
  const deadline = Date.now() + 90_000
  while ((await get('/')).text.includes(at) !== cdn) {
    assert(Date.now() < deadline, 'page did not switch asset source')
    await sleep(cdn ? 20 : 200)
  }
}
try {
  const session = (await s.send('GET', '/api/v1/session')).json
  assert.equal(session.state, 'setup')
  await waitFor(true)
  assert.deepEqual([...asked].sort(), files)
  for (const path of ['/', '/settings', '/?files=own', '/b/NOTHING']) {
    assert.deepEqual(await get(path), page(session, path !== '/?files=own'), path)
  }
  broken = true
  await waitFor(false)
  assert.deepEqual(await get('/'), page(session, false))
} finally {
  await s.stop()
  there.close()
}
console.log(name + ' exports and serves the built web assets')
