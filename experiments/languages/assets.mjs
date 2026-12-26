// Pages that load their files from another address (BOARDIE_ASSETS_URL): the same as the Go server's, only
// while that address has the right files, and what `boardie assets` writes.
//   node assets.mjs zig
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdirSync, readFileSync, rmSync } from 'node:fs'
import http from 'node:http'
import { setTimeout as sleep } from 'node:timers/promises'
import { out, program, start } from './lib.mjs'

const name = process.argv[2], port = 8500, folder = out + '/run/assets'
const files = {}
for (const n of ['go', name]) {
  const to = `${folder}-${n}`
  rmSync(to, { recursive: true, force: true })
  mkdirSync(to, { recursive: true })
  execFileSync('tar', ['x', '-C', to], { input: execFileSync(program(n), ['assets'], { maxBuffer: 1 << 26 }) })
  files[n] = to
}
execFileSync('diff', ['-r', files.go, files[name]], { stdio: 'inherit' })

let broken = false, asked = 0
const there = http.createServer((q, a) => {
  asked++
  if (broken) return a.writeHead(404).end()
  assert.equal(q.headers.origin, `http://localhost:${port}`)
  a.writeHead(200, { 'Access-Control-Allow-Origin': '*' }).end(readFileSync(files.go + q.url))
}).listen(port + 1, '127.0.0.1')
const at = `http://127.0.0.1:${port + 1}`, seen = {}
const get = async (s, path) => { const r = await s.send('GET', path); return { status: r.status, policy: r.headers['content-security-policy'], cache: r.headers['cache-control'], text: r.text } }
for (const n of ['go', name]) {
  broken = false
  const s = await start(n, port, { env: { BOARDIE_ASSETS_URL: at + '/' } })
  while (!(await get(s, '/')).text.includes(at)) await sleep(20)
  seen[n] = [await get(s, '/'), await get(s, '/settings'), await get(s, '/?files=own'), await get(s, '/b/NOTHING')]
  assert(!(seen[n][2].text + seen[n][2].policy).includes(at))
  if (n === name) {
    broken = true
    const before = asked
    while (asked === before) await sleep(200)
    await sleep(200)
    assert(!(await get(s, '/')).text.includes(at), 'the other address lost its files')
  }
  await s.stop()
}
there.close()
assert.deepEqual(seen[name], seen.go)
console.log(`${name} does the same as go`)
process.exit(0)
