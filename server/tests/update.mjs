// Tries an update from a published Go or Zig release to the Zig server, with the compose files that people have: it fills an
// install, updates it, compares everything, goes back to a backup, and updates once more.
//   node update.mjs <folder with the repository at that release> <old image> <new image> <PostgreSQL image>
// It uses a free loopback port and a unique zigmain- Compose project, and removes what it made.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { createHash, randomBytes } from 'node:crypto'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import net from 'node:net'
import { join } from 'node:path'

const [, , folder, before, after, postgres] = process.argv
if (!folder || !before?.startsWith('zigmain-') || !after?.startsWith('zigmain-') || !postgres?.startsWith('zigmain-')) throw new Error('Use scripts/check-update.mjs, or supply three zigmain- image names')
const port = await new Promise((ok, fail) => {
  const socket = net.createServer().on('error', fail).listen(0, '127.0.0.1', () => {
    const port = socket.address().port
    socket.close(() => ok(port))
  })
})
const base = `http://localhost:${port}`
const project = `zigmain-update-${process.pid}-${randomBytes(4).toString('hex')}`
const env = { ...process.env, COMPOSE_PROJECT_NAME: project, BOARDIE_PORT: `127.0.0.1:${port}`, BOARDIE_URL: base, POSTGRES_PASSWORD: 'only-for-this-check' }
const override = join(folder, 'zigmain-override.json')
const sh = (file, version, command, ...args) => {
  const services = { app: { image: version } }
  if (file === 'compose.yaml') services.db = { image: postgres }
  writeFileSync(override, JSON.stringify({ services }))
  return execFileSync(command, args, { cwd: folder, stdio: ['ignore', 'pipe', 'pipe'], maxBuffer: 1 << 28, env: { ...env, COMPOSE_FILE: `${file}:${override}` } }).toString()
}

const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64')
const account = { email: 'sam@example.com', password: 'only-for-this-check' }

/** Somebody with a browser, or a program with a key or token. */
const visitor = (token) => {
  const jar = {}
  const send = async (method, path, body, more = {}) => {
    const plain = body instanceof FormData || body instanceof URLSearchParams
    const r = await fetch(base + path, { method, redirect: 'manual', headers: { connection: 'close', ...(token ? { authorization: 'Bearer ' + token } : { cookie: Object.entries(jar).map((x) => x.join('=')).join('; ') }), ...(body && !plain && { 'content-type': 'application/json' }), ...more }, body: plain ? body : body && JSON.stringify(body) })
    for (const c of r.headers.getSetCookie()) { const [k, v] = c.split(';')[0].split(/=(.*)/s); if (/Max-Age=0|1970/.test(c)) delete jar[k]; else jar[k] = v }
    const bytes = Buffer.from(await r.arrayBuffer())
    return { status: r.status, bytes, to: r.headers.get('location'), json: r.headers.get('content-type')?.includes('json') ? JSON.parse(bytes) : undefined }
  }
  const ok = async (...a) => { const r = await send(...a); assert.ok(r.status < 400, `${a[0]} ${a[1]}: ${r.status} ${r.bytes.subarray(0, 300)}`); return r.json ?? r.bytes }
  return { jar, send, ok }
}

/** What an agent does to be approved by whoever sits at a browser. */
async function connect(browser, name, resource) {
  const agent = visitor(), redirect = 'http://localhost:7777/callback', verifier = randomBytes(32).toString('base64url')
  const { client_id } = await agent.ok('POST', '/oauth/register', { client_name: name, redirect_uris: [redirect] })
  const q = new URLSearchParams({ client_id, redirect_uri: redirect, response_type: 'code', state: 'some-long-state', code_challenge: createHash('sha256').update(verifier).digest('base64url'), code_challenge_method: 'S256', resource })
  const id = new URL((await browser.send('GET', '/oauth/authorize?' + q)).to, base).searchParams.get('request')
  const { url } = await browser.ok('POST', '/api/v1/approvals/' + id, { approve: true, name })
  const t = await agent.ok('POST', '/oauth/token', new URLSearchParams({ grant_type: 'authorization_code', code: new URL(url).searchParams.get('code'), redirect_uri: redirect, client_id, code_verifier: verifier }))
  return { client: client_id, ...t }
}
const renew = (t, token = t.refresh_token) => visitor().send('POST', '/oauth/token', new URLSearchParams({ grant_type: 'refresh_token', refresh_token: token, client_id: t.client }))
const tools = (token) => visitor(token).send('POST', '/mcp', { jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name: 'list_boards', arguments: {} } }, { accept: 'application/json, text/event-stream' })
const changed = (s) => s.slice(0, -5) + (s.at(-5) === 'A' ? 'B' : 'A') + s.slice(-4)

async function fill() {
  const sam = visitor()
  await sam.ok('POST', '/api/v1/setup', account)
  await sam.ok('PATCH', '/api/v1/me', { name: 'Sam', color: 'teal' })
  const b = await sam.ok('POST', '/api/v1/boards', { name: 'Kept, “with” ünïcode' }), v = await sam.ok('GET', '/api/v1/boards/' + b.id)
  const cards = []
  for (let i = 0; i < 30; i++) cards.push(await sam.ok('POST', `/api/v1/lists/${v.lists[i % v.lists.length].id}/cards`, { title: `Card ${i}`, description: `**Text** ${i}\n\n- one` }))
  const card = cards[0].id
  for (const [name, data] of [['dot.png', png], ['notes “1”.txt', 'Some notes'], ['large.bin', randomBytes(20 << 20)]]) { const f = new FormData(); f.append('file', new Blob([data]), name); await sam.ok('POST', `/api/v1/cards/${card}/attachments`, f) }
  const picture = new FormData(); picture.append('file', new Blob([png]), 'me.png'); await sam.ok('PUT', '/api/v1/me/picture', picture)
  await sam.ok('PATCH', '/api/v1/cards/' + card, { description: 'Another text' })
  await sam.ok('POST', `/api/v1/cards/${card}/comments`, { text: 'A comment\n\nwith more' })
  const list = await sam.ok('POST', `/api/v1/cards/${card}/checklists`, { name: 'Steps' })
  await sam.ok('POST', `/api/v1/checklists/${list.id}/items`, { text: 'One' })
  await sam.ok('POST', `/api/v1/cards/${cards[5].id}/archive`); await sam.ok('POST', `/api/v1/lists/${v.lists[1].id}/archive`)
  const old = await sam.ok('POST', '/api/v1/boards', { name: 'Archived' }); await sam.ok('POST', `/api/v1/boards/${old.id}/archive`)
  // Somebody else with an account of their own, and an invitation that is still open.
  const link = async (name) => (await sam.ok('POST', '/api/v1/invites', { name })).url.split('/').pop()
  const kim = visitor(); await kim.ok('POST', `/api/v1/invites/${await link('Kim')}/join`, { email: 'kim@example.com', password: account.password })
  const me = (await kim.ok('GET', '/api/v1/session')).person.id
  await sam.ok('PUT', `/api/v1/boards/${b.id}/people/${me}`, { role: 'write' })
  await kim.ok('PATCH', '/api/v1/cards/' + cards[2].id, { assignee: 'me' })
  const out = visitor(); await out.ok('POST', '/api/v1/session', { email: 'kim@example.com', password: account.password }); const ended = { ...out.jar }; await out.ok('DELETE', '/api/v1/session')
  const key = (await sam.ok('POST', '/api/v1/agents', { name: 'Script' })).key
  const s = { sam, kim, ended, key, board: b.id, code: b.code, card, open: await link('Noor'), idle: await connect(sam, 'Idle', base + '/mcp'), busy: await connect(sam, 'Busy', base + '/mcp'), cli: await connect(kim, 'Command line', base) }
  s.used = { ...s.busy }; Object.assign(s.busy, (await renew(s.busy)).json)
  return s
}

async function everything(s) {
  const all = {}
  for (const [name, who] of [['sam', s.sam], ['kim', s.kim], ['key', visitor(s.key)]]) {
    const get = async (path) => { const r = await who.send('GET', '/api/v1' + path); return r.json ? { status: r.status, json: JSON.parse(JSON.stringify(r.json, (k, v) => ['seq', 'lastActiveAt'].includes(k) ? undefined : v)) } : r.status }
    all[name] = { boards: await get('/boards'), board: await get('/boards/' + s.board), card: await get('/cards/' + s.card), history: await get(`/cards/${s.card}/history`), archive: await get('/archive'), people: await get('/people'), agents: await get('/agents') }
    for (const a of all[name].card.json.attachments) all[name][a.name] = createHash('sha256').update(await who.ok('GET', `/api/v1/attachments/${a.id}/file`)).digest('hex')
  }
  return all
}
/** What a new version adds to an answer isn't a loss. */
function same(was, is, at = '') {
  if (was && typeof was === 'object') { assert.ok(is && typeof is === 'object', at); if (Array.isArray(was)) assert.equal(is.length, was.length, at); for (const k of Object.keys(was)) same(was[k], is[k], `${at}.${k}`) } else assert.equal(is, was, at)
}

async function kept(s, all) {
  // Nobody signs in again here.
  assert.equal((await s.sam.ok('GET', '/api/v1/session')).state, 'open')
  assert.equal((await s.kim.ok('GET', '/api/v1/session')).person.name, 'Kim')
  same(all, await everything(s))
  const cookie = Object.keys(s.sam.jar).find((x) => !x.endsWith('-known'))
  for (const jar of [s.ended, { ...s.sam.jar, [cookie]: changed(s.sam.jar[cookie]) }]) { const x = visitor(); Object.assign(x.jar, jar); assert.equal((await x.send('GET', '/api/v1/boards')).status, 401) }
  // Agents go on, also one that has been away for longer than its access lasts.
  for (const t of [s.busy, s.idle]) assert.ok(!(await tools(t.access_token)).json.result.isError)
  assert.equal((await visitor(s.busy.access_token).send('GET', '/api/v1/boards')).status, 401) // only for MCP
  assert.equal((await visitor(s.cli.access_token).ok('GET', '/api/v1/boards')).length, 1)
  for (const bad of [changed(s.busy.access_token), s.busy.refresh_token, s.busy.access_token.split('.')[1], 'x.' + s.busy.access_token.split('.')[1]]) assert.equal((await tools(bad)).status, 401)
  for (const bad of [changed(s.idle.refresh_token), s.idle.access_token]) assert.equal((await renew(s.idle, bad)).status, 400)
  const next = await renew(s.idle); assert.equal(next.status, 200)
  assert.equal((await tools(s.idle.access_token)).status, 401)
  assert.equal((await tools(next.json.access_token)).status, 200)
  assert.equal((await renew(s.idle, next.json.refresh_token)).status, 200)
  // One that was already used before the update, so it may be stolen, ends it all.
  assert.equal((await renew(s.used)).status, 400)
  assert.equal((await tools(s.busy.access_token)).status, 401); assert.equal((await renew(s.busy)).status, 400)
  // The rest of what people do.
  const again = visitor(); await again.ok('POST', '/api/v1/session', account); await again.ok('PATCH', '/api/v1/cards/' + s.card, { title: 'After the update' })
  const f = new FormData(); f.append('file', new Blob(['After']), 'after.txt'); await s.sam.ok('POST', `/api/v1/cards/${s.card}/attachments`, f)
  const noor = visitor(); await noor.ok('POST', `/api/v1/invites/${s.open}/join`, { email: 'noor@example.com', password: account.password })
  await s.kim.ok('DELETE', '/api/v1/session'); assert.equal((await s.kim.send('GET', '/api/v1/boards')).status, 401)
}

const tmp = mkdtempSync(join(folder, 'zigmain-backups-'))
for (const file of ['compose.yaml', 'compose.sqlite.yaml']) {
  const up = (v) => sh(file, v, 'docker', 'compose', 'up', '-d', '--wait', '--no-build'), down = () => sh(file, before, 'docker', 'compose', 'down', '-v')
  try {
    console.log(file); up(before)
    const s = await fill(), all = await everything(s), jars = [{ ...s.sam.jar }, { ...s.kim.jar }], back = () => { Object.assign(s.sam.jar, jars[0]); Object.assign(s.kim.jar, jars[1]) }
    sh(file, before, 'scripts/backup', `${tmp}/${file}`)
    up(after); await kept(s, all); console.log(`  updated from ${before}`)
    // The scripts that people have also work with the new one.
    sh(file, after, 'scripts/backup', `${tmp}/${file}-after`)
    const later = await everything(Object.assign({}, s, { kim: s.sam }))
    // Never start the old server on a migrated database. Stop the new server,
    // restore the pre-update backup, then let restore start the old version.
    sh(file, after, 'docker', 'compose', 'stop', 'app')
    sh(file, before, 'scripts/restore', `${tmp}/${file}`, '--yes'); back()
    assert.deepEqual(await everything(s), all); console.log(`  went back to ${before} from a backup`)
    sh(file, after, 'scripts/restore', `${tmp}/${file}`, '--yes'); await kept(s, all); console.log('  restored that backup with the new one')
    sh(file, after, 'scripts/restore', `${tmp}/${file}-after`, '--yes'); back()
    same(later.sam, (await everything(Object.assign({}, s, { kim: s.sam }))).sam); console.log('  restored a backup of the new one')
    console.log(sh(file, after, 'sh', '-c', "docker compose logs app 2>&1 | grep -iv 'info' | tail -5; docker compose exec -T app boardie version"))
  } catch (e) { console.log(sh(file, after, 'sh', '-c', 'docker compose logs app 2>&1 | tail -15; docker compose ps -a')); console.log(e.stderr?.toString() ?? ''); process.exitCode = 1; throw e } finally { down() }
}
rmSync(tmp, { recursive: true })
console.log('Updating and going back work.')
