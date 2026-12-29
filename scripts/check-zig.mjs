// Everything that must pass for the Zig server before a release: its own tests, the same answers
// as recorded from Go, broken input and answers, and Go's tests of the app with both databases. In a container:
//   scripts/servers scripts/check-zig.mjs [part ...]
import { execFileSync, spawn } from 'node:child_process'
import { copyFileSync, mkdirSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { startPostgres } from '../load/postgres.mjs'
import { buildCLI } from './cli.mjs'
import { build, zigTests } from './servers.mjs'

// Go's tests that say nothing about the Zig server.
const goOnly = [
  'TestKnownBrowsersHaveTheirOwnAttempts', // reads the log of the Go program
]
const secondServer = 'TestUpdateMessage' // needs a second server on one SQLite file
const repo = resolve(import.meta.dirname, '..'), tests = join(repo, 'server/tests')
const out = mkdtempSync(join(tmpdir(), 'boardie-zig-'))
process.on('exit', () => rmSync(out, { recursive: true, force: true }))

/** Runs a program, and shows what it says only when it fails. */
const run = (command, args, { cwd = repo, env = {} } = {}) => new Promise((ok) => {
  let said = ''
  const child = spawn(command, args, { cwd, env: { ...process.env, ...env }, stdio: ['ignore', 'pipe', 'pipe'] })
  for (const from of [child.stdout, child.stderr]) from.on('data', (d) => { said = (said + d).slice(-60_000) })
  child.on('error', (e) => ok({ failed: true, said: String(e) }))
  child.on('close', (code) => ok({ failed: code !== 0, said }))
})
const script = (name, ...args) => run('node', [name, ...args], { cwd: tests, env: { OUT: out } })
let cli
function goTests(env, ...skip) {
  const exclude = [...goOnly, ...skip]
  const group = process.env.BOARDIE_TEST_GROUP
  if (!group) return run('go', ['test', '-count=1', './internal/app', '-skip', `^(${exclude.join('|')})$`], { env: { BOARDIE_TEST_SERVER: build('zig-testing'), BOARDIE_TEST_CLI: cli ??= buildCLI(), ...env } })

  // CI compiles once. Split the binary's own list, including examples and fuzz seeds.
  // Each group has a separate container and database. Keep subtests with their parent.
  if (!['1', '2', '3'].includes(group)) throw new Error('Expected group 1, 2, or 3')
  const cwd = join(repo, 'internal/app'), bin = join(repo, '.servers/bin')
  const app = join(bin, 'app.test')
  if (execFileSync(join(bin, 'zig-testing'), ['version'], { encoding: 'utf8' }).trim() !== 'test') throw new Error('Expected the test server')
  const names = execFileSync(app, ['-test.list=.'], { cwd, encoding: 'utf8' }).trim().split('\n')
    .filter(n => n && !n.startsWith('Benchmark') && !exclude.includes(n)).sort()
  // Inserting and pruning 5,000 clients and requests takes as long as a whole group.
  const slow = 'TestWhatIsKeptOfARequest'
  const selected = group === '3' ? names.filter(n => n === slow)
    : names.filter(n => n !== slow).filter((_, i) => i % 2 === Number(group) - 1)
  if (!selected.length) throw new Error('Empty integration group')
  console.log(`Group ${group} runs ${selected.length} of ${names.length} tests`)
  return run(app, ['-test.timeout=10m', `-test.run=^(${selected.join('|')})$`], {
    cwd, env: { BOARDIE_TEST_SERVER: join(bin, 'zig-testing'), BOARDIE_TEST_CLI: join(bin, 'boardie-cli'), ...env },
  })
}

// The recorded synthetic install, restored without starting Go.
let seeded
const seed = (...then) => (seeded ??= script('seed.mjs')).then((r) => r.failed ? r : script(...then))

let postgres
const database = () => (postgres ??= startPostgres())

// Only CI asks for the binaries downloaded from this run. Local checks always rebuild.
const program = name => process.env.BOARDIE_CHECK_BIN ? join(repo, '.servers/bin', name) : build(name)
const parts = {
  own: () => zigTests(run),
  same: () => seed('check.mjs', 'zig'),
  'same-proof': () => seed('prove-answers.mjs'),
  assets: () => { copyFileSync(program('go'), join(out, 'bin/go')); return script('assets.mjs', 'zig') },
  shares: () => seed('shares.mjs', 'zig'),
  two: async () => { const p = await database(); return run('node', ['two.mjs', 'zig'], { cwd: tests, env: { OUT: out, POSTGRES: p.address('postgres').replace('/postgres?sslmode=disable', '') } }) },
  moment: () => script('moment.mjs', 'zig'),
  answers: () => script('answers.mjs', 'zig'),
  broken: () => seed('broken.mjs', 'zig', '3000'),
  sqlite: () => goTests({ BOARDIE_TEST_DATABASE: 'sqlite' }, secondServer),
  postgres: async () => { const url = process.env.BOARDIE_TEST_POSTGRES_URL ?? (await database()).address('postgres'); return goTests({ BOARDIE_TEST_DATABASE: 'postgres', BOARDIE_TEST_POSTGRES_URL: url }) },
}
const chosen = process.argv.slice(2).length ? process.argv.slice(2) : Object.keys(parts).filter((name) => name !== 'same-proof')
for (const c of chosen) if (!parts[c]) throw new Error(`There is no part called ${c}. There are ${Object.keys(parts).join(', ')}.`)

mkdirSync(join(out, 'bin'))
// Unit tests build their own programs. The Go integration suites use zig-testing.
if (chosen.some((part) => !['own', 'sqlite', 'postgres'].includes(part))) {
  copyFileSync(program('zig'), join(out, 'bin/zig'))
}
let wrong = 0
for (const name of chosen) {
  const began = Date.now(), { failed, said } = await parts[name]()
  console.log(`${failed ? 'FAILED' : 'ok    '} ${name}, ${Math.round((Date.now() - began) / 1000)} s`)
  if (failed) { wrong++; console.log(said) }
}
console.log(wrong ? `${wrong} of ${chosen.length} failed` : 'All good.')
process.exit(wrong ? 1 : 0)
