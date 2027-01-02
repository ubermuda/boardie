// Used by scripts/check-install.
import fs from 'node:fs'
import { createHash, randomBytes } from 'node:crypto'
import { execFileSync } from 'node:child_process'
import assert from 'node:assert/strict'
const [, , step, state] = process.argv
const base = process.env.BOARDIE_URL
const account = { email: 'sam@example.com', password: 'only-for-this-check' }
let cookie = ''
async function call(method, path, body) {
  const form = body instanceof FormData
  const r = await fetch(base + path, { method, headers: { cookie, ...(form ? {} : { 'Content-Type': 'application/json' }) }, body: form ? body : body && JSON.stringify(body) })
  cookie = r.headers.getSetCookie().find((c) => !c.includes('-known='))?.split(';')[0] ?? cookie
  const b = Buffer.from(await r.arrayBuffer())
  assert.ok(r.ok, `${method} ${path}: ${r.status} ${b.subarray(0, 300)}`)
  return r.headers.get('content-type')?.includes('json') ? JSON.parse(b) : b
}
const attach = (card, name, data) => { const f = new FormData(); f.append('file', new Blob([data]), name); return call('POST', `/api/v1/cards/${card}/attachments`, f) }
const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64')
async function everything(s) {
  const { seq, ...board } = await call('GET', '/api/v1/boards/' + s.board)
  const card = await call('GET', '/api/v1/cards/' + s.card)
  const files = await Promise.all(card.attachments.map(async (a) => [a.name, createHash('sha256').update(await call('GET', `/api/v1/attachments/${a.id}/file`)).digest('hex')]))
  return { board, card: { ...card, seq: 0 }, files }
}
if (step === 'fill') {
  await call('POST', '/api/v1/setup', account)
  const b = await call('POST', '/api/v1/boards', { name: 'Kept' })
  const v = await call('GET', '/api/v1/boards/' + b.id)
  const c = await call('POST', `/api/v1/lists/${v.lists[0].id}/cards`, { title: 'Kept too', description: '**Yes**' })
  await attach(c.id, 'dot.png', png)
  await attach(c.id, 'notes.txt', 'Some notes')
  await attach(c.id, 'large.bin', randomBytes(20 << 20))
  const source = await call('GET', '/source.tar.gz')
  const files = (text) => text.split('\n').filter((f) => f && !f.endsWith('/')).sort()
  const packed = files(execFileSync('tar', ['tz'], { input: source }).toString()).map((f) => f.replace(/^boardie\//, ''))
  // The demo is a program of its own, and no build needs the Compose files. A new file or folder at the top needs a line in .dockerignore.
  const known = files(execFileSync('git', ['ls-files', '-co', '--exclude-standard']).toString()).filter((f) => !f.startsWith('demo/') && !/(^|\/)(docker-)?compose[^/]*\.ya?ml$/.test(f) && fs.existsSync(f))
  assert.deepEqual(packed.sort(), known, 'the source is every file that belongs to the repository, and no other')
  const licenses = (await call('GET', '/licenses.txt')).toString()
  for (const part of ['Zig, its standard library', 'SQLite', 'libjpeg-turbo', 'libwebp', 'Little CMS', 'preact', 'lucide']) assert.ok(licenses.includes(`\n${part}`), `${part} is in the license notices`)
  const s = { board: b.id, card: c.id }
  fs.writeFileSync(state, JSON.stringify({ ...s, all: await everything(s) }))
} else if (step === 'empty') {
  assert.equal((await call('GET', '/api/v1/session')).state, 'setup')
} else {
  const s = JSON.parse(fs.readFileSync(state, 'utf8'))
  await call('POST', '/api/v1/session', account)
  assert.deepEqual(await everything(s), s.all)
  if (step === 'same') await attach(s.card, 'after.txt', 'The folder can still be written to')
}
console.log(`${step}: ok`)
