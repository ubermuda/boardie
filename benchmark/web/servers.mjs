// Starts one Boardie program per version to compare, each with its own copy of the same boards.
// A version is a program for this computer: out/bin/<name>. It can differ in its web app or its server.
import { spawn } from 'node:child_process'
import { cpSync, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { setTimeout as sleep } from 'node:timers/promises'

const out = new URL('../out/web/', import.meta.url).pathname
const user = { email: 'sam@example.com', password: 'correct horse battery' }
export const sizes = [50, 1000, 5000]
const lists = ['Ideas', 'Next', 'Doing', 'Review', 'Done']
// Titles are as long as those of the other benchmark, on average, but not all the same length.
const words = 'with a title of a normal length that sometimes needs one more line than the others do'.split(' ')
const title = (n) => `Card ${String(n).padStart(4, '0')} ${words.slice(0, 4 + (n * 7) % 11).join(' ')}`

export async function call(at, method, path, body, headers) {
  const r = await fetch(`http://localhost:${at}/api/v1${path}`, { method, headers: { 'Content-Type': 'application/json', ...headers }, body: body && JSON.stringify(body) })
  if (!r.ok) throw new Error(`${method} ${path}: ${r.status} ${await r.text()}`)
  return { data: r.status === 204 ? null : await r.json().catch(() => null), cookie: r.headers.getSetCookie().map((c) => c.split(';')[0]).join('; ') }
}

async function run(program, data, port) {
  mkdirSync(data + '/files', { recursive: true })
  const child = spawn(program, [], { stdio: ['ignore', 'ignore', 'inherit'], env: { ...process.env, BOARDIE_URL: `http://localhost:${port}`, BOARDIE_LISTEN: `127.0.0.1:${port}`, BOARDIE_DATABASE_URL: `sqlite:${data}/boardie.db`, BOARDIE_FILES: data + '/files', BOARDIE_REQUESTS_PER_MINUTE: '1000000' } })
  process.on('exit', () => child.kill())
  for (let i = 0; ; i++) {
    try { if ((await fetch(`http://localhost:${port}/healthz`)).ok) break } catch {}
    if (i > 200) throw new Error(program + " didn't start")
    await sleep(50)
  }
  return { port, stop: () => new Promise((ok) => { child.on('exit', ok); child.kill() }) }
}

/** Fills one install with the boards, once. */
async function fill(program) {
  if (existsSync(out + 'boards.json')) return
  rmSync(out + 'filled', { recursive: true, force: true })
  const s = await run(program, out + 'filled', 8100), auth = {}
  await call(8100, 'POST', '/setup', user)
  auth.Cookie = (await call(8100, 'POST', '/session', user)).cookie
  await call(8100, 'PATCH', '/settings/sign-in', { localSignIn: 'ask' }, auth)
  const agent = (await call(8100, 'POST', '/agents', { name: 'Robin' }, auth)).data, boards = {}
  for (const size of sizes) {
    const { data } = await call(8100, 'POST', '/boards', { name: `Board of ${size}`, lists }, auth)
    const b = (await call(8100, 'GET', '/boards/' + data.id, undefined, auth)).data, cards = []
    for (let i = 0; i < size; i++) cards.push((await call(8100, 'POST', `/lists/${b.lists[i % 5].id}/cards`, { title: title(i), description: i % 3 ? 'What has to happen before this card is finished.' : '' }, auth)).data.id)
    boards[size] = { id: data.id, path: '/b/' + data.code, lists: b.lists.map((l) => l.id), cards }
  }
  await s.stop()
  writeFileSync(out + 'boards.json', JSON.stringify({ boards, cookie: auth.Cookie, agent }))
}

/** Gives back a port per name, the boards, and what signs in. */
export async function start(names) {
  mkdirSync(out, { recursive: true })
  // Another run would lose its data below.
  for (const i of names.keys()) if (await fetch(`http://localhost:${8101 + i}/healthz`).catch(() => null)) throw new Error('Something else runs on port ' + (8101 + i))
  await fill(out + 'bin/' + names[0])
  const known = JSON.parse(readFileSync(out + 'boards.json', 'utf8')), all = []
  for (const [i, name] of names.entries()) {
    const data = `${out}run/${i}`
    rmSync(data, { recursive: true, force: true })
    cpSync(out + 'filled', data, { recursive: true })
    // The same program twice is a control: `base` and `base:again`.
    all.push({ name, ...await run(out + 'bin/' + name.split(':')[0], data, 8101 + i) })
  }
  return { ...known, all, stop: () => Promise.all(all.map((s) => s.stop())) }
}
