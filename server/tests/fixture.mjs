// A disposable install made only by seed.mjs, never a user's database.
import { createHash } from 'node:crypto'
import { mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { DatabaseSync } from 'node:sqlite'
import { brotliCompressSync, brotliDecompressSync, constants } from 'node:zlib'
import { known, out, remember } from './lib.mjs'

export const fixturePath = new URL('./go-answers.json.br', import.meta.url)
// Compressed, because every recording stays in the repository's history: 33 MB of JSON, or 2.5.
const squeeze = (data) => brotliCompressSync(data, { params: { [constants.BROTLI_PARAM_QUALITY]: 9, [constants.BROTLI_PARAM_LGWIN]: 24 } })
export const packFixture = (fixture) => squeeze(Buffer.from(JSON.stringify(fixture)))
const parse = (data) => JSON.parse(data[0] === 0x7b ? data : brotliDecompressSync(data)) // the recorder's own copy is plain JSON
export function readFixture() {
  const file = process.env.BOARDIE_ANSWERS ?? fixturePath
  let fixture
  try { fixture = parse(readFileSync(file)) } catch (e) {
    throw new Error('Cannot read Go answers. Record them with scripts/servers scripts/record-zig-answers.mjs.', { cause: e })
  }
  if (fixture.format !== 1 || !fixture.expected || !fixture.seed || !fixture.known) throw new Error('Invalid Go answers fixture')
  return fixture
}

const quote = (name) => '"' + name.replaceAll('"', '""') + '"'
const tables = (db) => db.prepare("SELECT name FROM sqlite_schema WHERE type = 'table' AND name NOT LIKE 'sqlite_%' ORDER BY name").all().map((x) => x.name)
const timeColumns = (db, table) => db.prepare(`PRAGMA table_info(${quote(table)})`).all().filter((x) => x.type.toLowerCase() === 'timestamp').map((x) => x.name)
// Application timestamps are integer microseconds; the migration ledger also has
// a textual timestamp. Keep that metadata unchanged, and preserve API precision.
const iso = (us) => new Date(Math.floor(us / 1000)).toISOString().slice(0, 19) + (us % 1_000_000 ? '.' + String(us % 1_000_000).padStart(6, '0').replace(/0+$/, '') : '') + 'Z'

export function captureSeed(commit) {
  const k = known(), path = out + '/seed/boardie.db', db = new DatabaseSync(path)
  // No usable session, signing key, or random API key goes in the fixture. The password
  // belongs to the synthetic example.com account; its hash is needed to sign in.
  k.cookie = 'recorded-person'
  k.key = 'kb_' + '0'.repeat(40)
  db.exec('DELETE FROM sessions; DELETE FROM secrets; DELETE FROM browsers;')
  db.prepare('UPDATE agents SET key_hash = ?, key_ending = ?').run(createHash('sha256').update(k.key).digest(), k.key.slice(-4))
  db.exec('PRAGMA wal_checkpoint(TRUNCATE); VACUUM;')
  const times = new Set()
  for (const table of tables(db)) for (const column of timeColumns(db, table)) {
    for (const row of db.prepare(`SELECT DISTINCT ${quote(column)} AS t FROM ${quote(table)} WHERE typeof(${quote(column)}) = 'integer' AND ${quote(column)} != 0`).all()) times.add(row.t)
  }
  db.close()
  remember(k)
  return { format: 1, commit, recordedAt: new Date().toISOString(), known: k, times: [...times].sort((a, b) => a - b), seed: squeeze(readFileSync(path)).toString('base64') }
}

export function restoreSeed(fixture) {
  rmSync(out + '/seed', { recursive: true, force: true })
  mkdirSync(out + '/seed/files', { recursive: true })
  const path = out + '/seed/boardie.db'
  writeFileSync(path, brotliDecompressSync(Buffer.from(fixture.seed, 'base64')))
  // Keep seed ages and ordering relative to new changes as they were at recording.
  // Undo exactly this shift when comparing; zero timestamp sentinels stay zero.
  const shift = (Date.now() - Date.parse(fixture.recordedAt)) * 1000
  const db = new DatabaseSync(path), names = tables(db)
  const forward = new Map(fixture.times.map((t) => [iso(t), iso(t + shift)]))
  const timestamp = /\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(?:\.\d{1,6})?Z/g
  db.exec('BEGIN')
  for (const table of names) for (const column of timeColumns(db, table)) {
    db.prepare(`UPDATE ${quote(table)} SET ${quote(column)} = ${quote(column)} + ? WHERE typeof(${quote(column)}) = 'integer' AND ${quote(column)} != 0`).run(shift)
  }
  for (const row of db.prepare('SELECT owner_id, seq, payload FROM events').all()) {
    db.prepare('UPDATE events SET payload = ? WHERE owner_id = ? AND seq = ?').run(row.payload.replace(timestamp, (t) => forward.get(t) ?? t), row.owner_id, row.seq)
  }
  db.exec('COMMIT')
  db.close()
  remember({ ...fixture.known, seedTimes: fixture.times.map((t) => [t + shift, t]) })
}

export function seedTimeNormalizer(k) {
  const numbers = new Map(k.seedTimes ?? []), strings = new Map([...numbers].map(([now, was]) => [iso(now), iso(was)]))
  return { text: (time) => strings.get(time), number: (time) => numbers.get(time) }
}
