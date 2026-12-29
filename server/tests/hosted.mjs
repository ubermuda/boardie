// Fills PostgreSQL with the synthetic people and boards used by churn.mjs.
// POSTGRES=postgres://postgres@127.0.0.1:5432 node hosted.mjs
import { execFileSync } from 'node:child_process'
import { start } from './lib.mjs'

const port = 8400
const PEOPLE = 1000, CARDS = 50

{
  const at = process.env.POSTGRES, address = (db) => `${at}/${db}?sslmode=disable`
  const sql = (db, text) => execFileSync('psql', [address(db), '-qAtv', 'ON_ERROR_STOP=1', '-f', '-'], { input: text }).toString().trim()
  const fresh = (db, from) => sql('postgres', `DROP DATABASE IF EXISTS ${db};\nCREATE DATABASE ${db}${from ? ' TEMPLATE ' + from : ''};`)
  if (sql('postgres', `SELECT count(*) FROM pg_database WHERE datname = 'hosted_seed'`) === '0' || process.env.FILL) {
    fresh('hosted_seed')
    // One board made the normal way, and then the same for everybody.
    const s = await start('zig', port, { env: { BOARDIE_DATABASE_URL: address('hosted_seed') } })
    const must = async (...a) => { const r = await s.send(...a); if (r.status >= 300) throw new Error(`${a[0]} ${a[1]}: ${r.status} ${r.text}`); return r }
    await must('POST', '/api/v1/setup', { email: 'sam@example.com', password: 'correct horse battery' })
    const r = await must('POST', '/api/v1/session', { email: 'sam@example.com', password: 'correct horse battery' })
    const as = { headers: { Cookie: r.headers['set-cookie'].map((c) => c.split(';')[0]).join('; ') } }
    s.key = (await must('POST', '/api/v1/agents', { name: 'Robin' }, as)).json.key
    const b = (await must('POST', '/api/v1/boards', { name: 'First', lists: ['Ideas', 'Doing', 'Done'] })).json, lists = (await must('GET', '/api/v1/boards/' + b.id)).json.lists
    for (let i = 0; i < CARDS; i++) await must('POST', `/api/v1/lists/${lists[i % 3].id}/cards`, { title: `Card ${i} with a title of a normal length`, description: 'What has to happen before this card is finished.' })
    await s.stop()
    const id = (k, n) => `md5('${k}' || ${n})::uuid`, copy = (t, from, set) => {
      const cols = sql('hosted_seed', `SELECT column_name FROM information_schema.columns WHERE table_name = '${t}' AND table_schema = 'public' ORDER BY ordinal_position`).split('\n')
      return `INSERT INTO ${t} (${cols.join(', ')}) SELECT ${cols.map((c) => set[c] ?? 'x.' + c).join(', ')} FROM ${t} x, generate_series(1, ${PEOPLE}) i ${from};\n`
    }
    sql('hosted_seed', copy('people', '', { id: id('person', 'i'), name: `'Person ' || i`, named: 'true', email: `'person' || i || '@example.com'` })
      + copy('boards', '', { id: id('board', 'i'), code: `'B' || i`, name: `'Board ' || i` })
      + copy('board_codes', '', { code: `'B' || i`, board_id: id('board', 'i') })
      + copy('lists', '', { id: id('list', 'i || x.id'), board_id: id('board', 'i') })
      + copy('cards', '', { id: id('card', 'i || \'-\' || x.number'), board_id: id('board', 'i'), list_id: id('list', 'i || x.list_id') })
      // Everybody is on their own board and on those of the two after them.
      + `INSERT INTO board_people SELECT ${id('board', '(i + k) % ' + PEOPLE + ' + 1')}, ${id('person', 'i')}, CASE k WHEN 0 THEN 'admin' ELSE 'write' END FROM generate_series(1, ${PEOPLE}) i, generate_series(0, 2) k;\n`
      + copy('agents', '', { id: id('agent', 'i'), person_id: id('person', 'i'), key_hash: `sha256(('kb_person' || lpad(i::text, 36, '0'))::bytea)`, key_ending: `right(lpad(i::text, 36, '0'), 4)` })
      + 'VACUUM ANALYZE;')
  }
}
console.log('The hosted seed is ready for churn.mjs.')
