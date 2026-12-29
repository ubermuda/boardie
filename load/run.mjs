// Puts a server under load: see README.md.
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { parseArgs } from 'node:util'
import { build } from '../scripts/servers.mjs'
import { buildRelease } from './last.mjs'
import { fill, median, open } from './lib.mjs'
import { startPostgres } from './postgres.mjs'

const names = ['speed', 'live', 'crowd', 'large', 'stalled', 'growth']
const { values: o, positionals } = parseArgs({
  allowPositionals: true,
  options: {
    against: { type: 'string' }, database: { type: 'string', default: 'sqlite' }, rounds: { type: 'string' },
    minutes: { type: 'string' }, people: { type: 'string' }, pace: { type: 'string' }, save: { type: 'string' },
  },
})
const stop = (text) => { console.error(text); process.exit(2) }
const short = positionals.includes('short'), wanted = positionals.filter((p) => names.includes(p))
// What is left are servers: reference, zig, or paths to programs.
const chosen = positionals.filter((p) => p !== 'short' && !names.includes(p)).flatMap((p) => (p === 'both' ? ['reference', 'zig'] : p))
for (const c of chosen) if (!['reference', 'zig'].includes(c) && !c.includes('/')) stop(`There is no test or server ${c}. Tests: ${names.join(', ')}. Servers: reference, zig, both, or the path to a program.`)
if (!chosen.length) chosen.push('zig')
if (!['sqlite', 'postgres'].includes(o.database)) stop('The database is sqlite or postgres.')
if (process.platform !== 'linux') stop('This reads the memory of the server from Linux. Use: just load')
const number = (v) => (v === undefined ? undefined : Number(v))
const options = { short, minutes: number(o.minutes), people: number(o.people), pace: number(o.pace) }

// With --against, a server fails when it is this much slower or larger than that version. They take
// turns on the same computer, because times from another computer or day can't be compared.
const slower = 1.4, larger = 1.25
const least = { ms: 0.5, mb: 8 } // smaller differences are noise

const program = {}
for (const c of chosen) program[c] = build(c)
let against
if (o.against) {
  const other = /^(last|v\d.*)$/.test(o.against) ? buildRelease(o.against) : { name: o.against, program: build(o.against) }
  against = program[other.name] && other.program === program[other.name] ? other.name + ' again' : other.name
  program[against] = other.program
}
const servers = Object.keys(program)

const folder = mkdtempSync(join(tmpdir(), 'boardie-load-')), seed = join(folder, 'seed')
process.on('exit', () => rmSync(folder, { recursive: true, force: true }))
for (const signal of ['SIGINT', 'SIGTERM']) process.on(signal, () => process.exit(130))
const postgres = o.database === 'postgres' && await startPostgres()

// The other version makes the data, so the new one also has to take it over.
mkdirSync(seed)
postgres?.create?.('seed')
const known = await fill(program[against ?? servers[0]], { data: seed, ...(postgres && { database: postgres.address('seed') }) })

const show = (v) => (v === undefined ? '' : v.ms !== undefined ? `${v.ms.toFixed(v.ms < 10 ? 2 : 0)} ms` : v.mb !== undefined ? `${v.mb.toFixed(0)} MB` : String(v.count))
const problems = [], all = {}
let run = 0

async function once(name, test, server, round) {
  const data = join(folder, `run-${++run}`)
  let s
  try {
    if (postgres) postgres.create(`run${run}`, 'seed')
    s = await open(program[server], { from: seed, data, ...(postgres && { database: postgres.address(`run${run}`) }) })
    s.key = known.key
    return await test.run(s, known, { ...options, say: (text) => console.log(`  ${server}: ${text}`) })
  } catch (e) {
    const gone = s?.exited ? `, and the server stopped (${s.exited.signal ?? s.exited.code}): ${s.log().slice(-1000)}` : ''
    problems.push(`${server}, ${name}, round ${round}: ${e.message}${gone}`)
  } finally {
    await s?.stop()
    if (postgres) postgres.drop(`run${run}`)
    rmSync(data, { recursive: true, force: true })
  }
}

for (const name of wanted.length ? wanted : names) {
  const test = await import(`./tests/${name}.mjs`), rounds = number(o.rounds) ?? (against ? 3 : 1)
  console.log(`\n${test.about}`)
  const results = Object.fromEntries(servers.map((s) => [s, []])), before = problems.length
  // A test that only looks at memory can have all servers at the same time.
  if (test.together) await Promise.all(servers.map(async (s) => results[s].push(await once(name, test, s, 1))))
  else for (let r = 0; r < rounds; r++) for (const s of r % 2 ? servers.toReversed() : servers) results[s].push(await once(name, test, s, r + 1))
  const middle = {}
  for (const s of servers) {
    middle[s] = {}
    const good = results[s].filter(Boolean)
    for (const what of Object.keys(good[0] ?? {})) {
      const first = good[0][what], unit = Object.keys(first)[0]
      middle[s][what] = { ...first, [unit]: median(good.map((g) => g[what][unit])) }
    }
  }
  all[name] = middle
  const width = Math.max(20, ...servers.map((s) => s.length + 2))
  console.log(`  ${''.padEnd(56)}${servers.map((s) => s.padStart(width)).join('')}`)
  for (const what of new Set(servers.flatMap((s) => Object.keys(middle[s])))) {
    const notes = []
    for (const s of servers) {
      const v = middle[s][what], old = s !== against && middle[against]?.[what]
      if (!v) continue
      const unit = Object.keys(v)[0], bad = []
      if (v.limit !== undefined && v[unit] > v.limit) bad.push(`more than ${v.limit.toFixed(0)}`)
      if (old && !v.rough && least[unit] && v[unit] > old[unit] * (unit === 'ms' ? slower : larger) && v[unit] > old[unit] + least[unit]) bad.push(`${(v[unit] / old[unit]).toFixed(1)} times that of ${against}`)
      if (bad.length && s !== against) problems.push(`${s}, ${what}: ${show(v)}, ${bad.join(' and ')}`)
      if (bad.length) notes.push(`${s}: ${bad.join(', ')}`)
    }
    console.log(`  ${what.padEnd(56)}${servers.map((s) => show(middle[s][what]).padStart(width)).join('')}${notes.length ? '  ← ' + notes.join('; ') : ''}`)
  }
  for (const p of problems.slice(before).filter((p) => p.includes(', round '))) console.log('  ' + p)
}
if (o.save) writeFileSync(o.save, JSON.stringify({ at: new Date().toISOString(), servers, against, database: o.database, options, results: all }, null, 2) + '\n')
console.log(problems.length ? `\nNot good:\n${problems.map((p) => '- ' + p).join('\n')}` : '\nAll good.')
process.exit(problems.length ? 1 : 0)
