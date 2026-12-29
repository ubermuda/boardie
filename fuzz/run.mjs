// Sends random and broken input to a running server, and checks what comes back.
// See README.md, or: node fuzz/run.mjs --help
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { parseArgs } from 'node:util'
import { build, memory, start } from '../scripts/servers.mjs'
import { Looser, Servers, Wrong, send } from './lib.mjs'
import { Random, strangeKeys } from './random.mjs'

const parts = ['api', 'text', 'links', 'uploads', 'http']
const help = `Usage: just fuzz [go|zig|both] [${parts.join('|')}] [options]

  both            sends the same to both servers, and compares their answers
  --seconds 60    how long, for all parts together
  --seed 1        start with other random values. Without one, each run is different
  --round 12      only this round, to repeat one that went wrong
  --database URL  a PostgreSQL database, instead of SQLite. Not with both`

const { values: o, positionals } = parseArgs({ allowPositionals: true, options: { seconds: { type: 'string', default: '60' }, seed: { type: 'string' }, round: { type: 'string' }, database: { type: 'string', default: 'sqlite' }, help: { type: 'boolean' } } })
const which = positionals.find((x) => !parts.includes(x)) ?? 'zig', chosen = positionals.filter((x) => parts.includes(x))
if (o.help || !(Number(o.seconds) > 0) || which === 'both' && o.database !== 'sqlite') { console.log(help); process.exit(o.help ? 0 : 2) }
const seed = o.seed ?? String(Date.now() % 1e6), names = which === 'both' ? ['go', 'zig'] : [which]
const most = 300 // MB that a server may use

if (which === 'both') strangeKeys.splice(3)
for (const n of names) build(n)

/** Starts a server with an account and an agent. */
async function ready(server) {
  const s = await start({ server, database: o.database, env: {
    // Nothing goes to other servers.
    BOARDIE_RELEASES_URL: 'http://127.0.0.1:1/', BOARDIE_GRAVATAR_URL: 'http://127.0.0.1:1/', BOARDIE_LINK_TITLES: 'off',
  } })
  const jar = new Map(), account = { email: 'fuzz@example.com', password: 'only for fuzz tests' }
  const post = async (method, path, body) => {
    const r = await send(s, { method, path: '/api/v1' + path, body: JSON.stringify(body), headers: { 'Content-Type': 'application/json', ...(s.cookie && { Cookie: s.cookie }) } })
    if (r.status >= 300) throw new Error(`${path} answers ${r.status}: ${r.bytes}`)
    for (const c of r.headers['set-cookie'] ?? []) { const [name, value] = c.split(';')[0].split('='); jar.set(name, value) }
    s.cookie = [...jar].map((x) => x.join('=')).join('; ')
    return r.bytes.length ? JSON.parse(r.bytes) : undefined
  }
  await post('POST', '/setup', account)
  await post('PATCH', '/settings/sign-in', { localSignIn: 'ask' })
  await post('PATCH', '/me', { name: 'Robin' })
  const { key, agent } = await post('POST', '/agents', { name: 'Fuzz' })
  const { person } = await post('GET', '/session')
  Object.assign(s, { key, names: new Map(), keep: [person.id, agent?.id] })
  return s
}

const api = JSON.parse(readFileSync(new URL('../web/openapi.json', import.meta.url)))
let servers, wrong = 0, looser = 0, most_used = {}
const found = new Map()

async function begin() {
  servers = new Servers(await Promise.all(names.map(ready)), api)
  const a = await servers.ask('list the tools', { method: 'POST', path: '/mcp', headers: { Accept: 'application/json, text/event-stream' }, body: { jsonrpc: '2.0', id: 1, method: 'tools/list' }, same: false })
  servers.tools = (a.json ?? JSON.parse(/^data: ?(.*)$/m.exec(a.text)[1])).result.tools
}

/** Stops the servers, and looks at what they leave behind. */
async function end() {
  for (const s of servers.all) {
    const n = s.exited ? 0 : memory(s)
    most_used[s.server] = Math.max(most_used[s.server] ?? 0, n)
    if (n > most) report('all', '', new Wrong(`${s.server} uses ${Math.round(n)} MB`))
    for (const l of s.log().split('\n')) if (/panic|level=ERROR| ERROR /.test(l)) report('the log', '', new Wrong(`${s.server} logs: ${l.slice(0, 400)}`))
    if (o.database === 'sqlite') {
      const { DatabaseSync } = await import('node:sqlite')
      const db = new DatabaseSync(join(s.data, 'boardie.db'))
      const ok = db.prepare('PRAGMA integrity_check').all().map((x) => x.integrity_check).join(), lost = db.prepare('PRAGMA foreign_key_check').all()
      if (ok !== 'ok' || lost.length) report('the database', '', new Wrong(`${s.server} leaves a damaged database: ${ok} ${JSON.stringify(lost.slice(0, 3))}`))
      db.close()
    }
    await s.stop()
  }
}

function report(part, round, e) {
  if (e instanceof Looser) looser++
  else wrong++
  // The same problem usually shows up many times, with other values.
  const last = round === '' ? e.message.slice(0, 60) : servers.trace.at(-1)?.split(/ base64:|\?| \{/)[0].replace(/[^/ ]{20,}/g, '*') + /"name":"\w+","arg/.exec(servers.trace.at(-1))
  const same = [part, e.constructor.name, last, ...e.message.matchAll(/(?:: |and )(\d{3}) /g)].join()
  found.set(same, (found.get(same) ?? 0) + 1)
  if (found.get(same) > 1) return
  console.log(`\n${e instanceof Looser ? 'Looser' : 'WRONG'} in ${part}${round === '' ? '' : `, round ${round}`}: ${e.message}`)
  if (round === '') return
  mkdirSync(new URL('out/', import.meta.url), { recursive: true })
  const to = new URL(`out/${which.replace(/.*\//, '')}-${part}-${seed}-${round}.txt`, import.meta.url)
  writeFileSync(to, `${e.stack}\n\n${servers.trace.join('\n')}\n`)
  console.log(`  again: just fuzz ${which} ${part} --seed ${seed} --round ${round}\n  all requests of the round: ${to.pathname}`)
}

console.log(`Fuzzing ${names.join(' and ')} with seed ${seed}`)
await begin()
for (const part of chosen.length ? chosen : parts) {
  const { round } = await import(`./${part}.mjs`), until = performance.now() + Number(o.seconds) * 1000 / (chosen.length || parts.length)
  let n = Number(o.round ?? 1), before = servers.sent
  for (; o.round ? n === Number(o.round) : performance.now() < until; n++) {
    servers.begin()
    try {
      await round(new Random(seed, part, n), servers)
    } catch (e) {
      report(part, n, e)
      if (!(e instanceof Wrong)) throw e
      // After a difference, the two don't have the same data any more. And one may be gone.
      if (servers.all.some((s) => s.exited) || names.length > 1) { const { sent, worked } = servers; await end(); await begin(); Object.assign(servers, { sent, worked }) }
    }
  }
  console.log(`${part}: ${o.round ? 1 : n - 1} rounds, ${servers.sent - before} requests`)
}
// These need somebody else, or never may.
const hopeless = ['preview-delete-me', 'get-seats', 'get-invite', 'decline-invite', 'accept-terms', 'ask-for-seat', 'join-waiting-list', 'leave-waiting-list', 'unshare-board', 'answer-ask', 'get-approval', 'answer-approval', 'get-attachment-preview', 'get-picture', 'trade a code', 'sign in']
const never = [...servers.worked].filter(([k, [asked, ok]]) => asked > 20 && !ok && !hopeless.includes(k)).map(([k]) => k)
await end()
if (never.length) console.log(`Never worked: ${never.join(', ')}`)
console.log(Object.entries(most_used).map(([s, n]) => `${s} used ${Math.round(n)} MB`).join(', '))
if (looser) console.log(`${looser} times the second server took what the first refused`)
console.log(wrong ? `${wrong} times something went wrong` : 'Nothing went wrong.')
process.exit(wrong ? 1 : 0)
