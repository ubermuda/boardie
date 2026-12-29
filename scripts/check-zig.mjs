// Everything that must pass for the Zig server before a release: its own tests, the same answers
// as recorded from Go, broken input and answers, and Go's tests of the app with both databases. In a container:
//   scripts/servers scripts/check-zig.mjs [part ...]
import { spawn } from 'node:child_process'
import { copyFileSync, mkdirSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { startPostgres } from '../load/postgres.mjs'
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
const goTests = (env, ...skip) => run('go', ['test', '-count=1', './internal/app', '-skip', `^(${[...goOnly, ...skip].join('|')})$`], { env: { BOARDIE_TEST_SERVER: build('zig-testing'), ...env } })

// The recorded synthetic install, restored without starting Go.
let seeded
const seed = (...then) => (seeded ??= script('seed.mjs')).then((r) => r.failed ? r : script(...then))

let postgres
const database = () => (postgres ??= startPostgres())

const parts = {
  own: () => zigTests(run),
  same: () => seed('check.mjs', 'zig'),
  'same-proof': () => seed('prove-answers.mjs'),
  assets: () => { copyFileSync(build('go'), join(out, 'bin/go')); return script('assets.mjs', 'zig') },
  shares: () => seed('shares.mjs', 'zig'),
  two: async () => { const p = await database(); return run('node', ['two.mjs', 'zig'], { cwd: tests, env: { OUT: out, POSTGRES: p.address('postgres').replace('/postgres?sslmode=disable', '') } }) },
  moment: () => script('moment.mjs', 'zig'),
  answers: () => script('answers.mjs', 'zig'),
  broken: () => seed('broken.mjs', 'zig', '3000'),
  sqlite: () => goTests({ BOARDIE_TEST_DATABASE: 'sqlite' }, secondServer),
  postgres: async () => { const p = await database(); return goTests({ BOARDIE_TEST_DATABASE: 'postgres', BOARDIE_TEST_POSTGRES_URL: p.address('postgres') }) },
}
const chosen = process.argv.slice(2).length ? process.argv.slice(2) : Object.keys(parts).filter((name) => name !== 'same-proof')
for (const c of chosen) if (!parts[c]) throw new Error(`There is no part called ${c}. There are ${Object.keys(parts).join(', ')}.`)

mkdirSync(join(out, 'bin'))
// Unit tests build their own programs. The Go integration suites use zig-testing.
if (chosen.some((part) => !['own', 'sqlite', 'postgres'].includes(part))) {
  copyFileSync(build('zig'), join(out, 'bin/zig'))
}
let wrong = 0
for (const name of chosen) {
  const began = Date.now(), { failed, said } = await parts[name]()
  console.log(`${failed ? 'FAILED' : 'ok    '} ${name}, ${Math.round((Date.now() - began) / 1000)} s`)
  if (failed) { wrong++; console.log(said) }
}
console.log(wrong ? `${wrong} of ${chosen.length} failed` : 'All good.')
process.exit(wrong ? 1 : 0)
