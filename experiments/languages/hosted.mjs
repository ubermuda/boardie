// What matters when one party runs Boardie for many others.
//   node hosted.mjs many <rounds> go zig   one server on PostgreSQL, 1,000 people with 1,000 boards
//   node hosted.mjs small go zig           a server for each customer: 20 of them on SQLite, at the same time
// PostgreSQL is at POSTGRES, such as postgres://postgres@127.0.0.1:5432. The server has cores 0 and 1, the
// program that asks has cores 2 and 3, and PostgreSQL takes what it finds.
import { execFileSync, spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import { appendFileSync, readFileSync, writeFileSync } from 'node:fs'
import { createInterface } from 'node:readline'
import { setTimeout as sleep } from 'node:timers/promises'
import { known, out, start } from './lib.mjs'

const [what, ...rest] = process.argv.slice(2), results = process.env.RESULTS ?? out + '/hosted.jsonl', port = 8400
const cpu = (pid) => { const f = readFileSync(`/proc/${pid}/stat`, 'utf8').split(') ')[1].split(' '); return (+f[11] + +f[12]) * 10 }
const memory = (pid) => { const s = readFileSync(`/proc/${pid}/status`, 'utf8'), of = (n) => Math.round(+s.match(new RegExp(n + ':\\s+(\\d+)'))[1] / 102.4) / 10; return { held: of('RssAnon'), all: of('VmRSS') } }
const save = (v) => { appendFileSync(results, JSON.stringify(v) + '\n'); console.log(JSON.stringify(v)) }
const PEOPLE = 1000, CARDS = 50, key = (i) => `kb_person${String(i).padStart(36, '0')}`

if (what === 'many') {
  const at = process.env.POSTGRES, address = (db) => `${at}/${db}?sslmode=disable`
  const sql = (db, text) => execFileSync('psql', [address(db), '-qAtv', 'ON_ERROR_STOP=1', '-f', '-'], { input: text }).toString().trim()
  const fresh = (db, from) => sql('postgres', `DROP DATABASE IF EXISTS ${db};\nCREATE DATABASE ${db}${from ? ' TEMPLATE ' + from : ''};`)
  if (sql('postgres', `SELECT count(*) FROM pg_database WHERE datname = 'hosted_seed'`) === '0' || process.env.FILL) {
    fresh('hosted_seed')
    // One board made the normal way, and then the same for everybody.
    const s = await start('go', port, { env: { BOARDIE_DATABASE_URL: address('hosted_seed') } })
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
  const uuid = (k, n) => createHash('md5').update(k + n).digest('hex').replace(/(.{8})(.{4})(.{4})(.{4})/, '$1-$2-$3-$4-')
  const list = (name, all) => { writeFileSync(`${out}/${name}.txt`, all.join('\n') + '\n'); return `${out}/${name}.txt` }
  // One in five opens a board, two open a card, and two change a card's title, each time somebody else.
  const asks = list('hosted-asks', Array.from({ length: 5000 }, (_, n) => {
    const i = (n * 377) % PEOPLE + 1, board = (i + n % 3) % PEOPLE + 1, card = uuid('card', `${board}-${n % CARDS + 1}`)
    return `key=${key(i)} ` + (n % 5 === 0 ? `GET /api/v1/boards/${uuid('board', board)}` : n % 5 < 3 ? `GET /api/v1/cards/${card}` : `PATCH /api/v1/cards/${card} {"title":"A change made at ######## by somebody"}`)
  }))
  const [rounds, ...names] = rest
  for (let round = 1; round <= rounds; round++) for (const name of names.map((n) => [Math.random(), n]).sort().map((x) => x[1])) for (const [people, pace] of [[100, 5], [PEOPLE, 50], [PEOPLE, 300]]) {
    const [program, limit = 32] = name.split('@')
    fresh('hosted_run', 'hosted_seed')
    const s = await start(program, port, { cores: '0,1', env: { GOMEMLIMIT: limit + 'MiB', BOARDIE_DATABASE_URL: address('hosted_run') } })
    await sleep(500)
    const idle = memory(s.pid), follow = list('hosted-follow', Array.from({ length: people }, (_, i) => `key=${key(i + 1)} GET /api/v1/events`))
    const p = spawn('taskset', ['-c', '2,3', out + '/load', String(port), '-', 'crowd', String(pace), '12', follow, asks], { stdio: ['pipe', 'pipe', 'inherit'] }), all = []
    let before, connected
    for await (const l of createInterface(p.stdout)) {
      if (l !== 'ready') { all.push(JSON.parse(l)); continue }
      await sleep(500)
      connected = memory(s.pid)
      before = cpu(s.pid)
      p.stdin.end('\n')
    }
    if (all.length < 2) throw new Error('no answer')
    const databases = +sql('postgres', `SELECT count(*) FROM pg_stat_activity WHERE datname = 'hosted_run'`)
    save({ what, name, round, people, pace, idle, connected, after: memory(s.pid), cpu: (cpu(s.pid) - before) / all[0].n, answer: all[0], heard: all[1], connections: databases })
    await s.stop()
  }
}

if (what === 'small') {
  const COUNT = 20, k = known()
  for (const name of rest) {
    const all = await Promise.all(Array.from({ length: COUNT }, (_, i) => start(name, port + i, { env: { GOMEMLIMIT: '32MiB' } })))
    // What is shared between them, such as the program itself, counts once.
    const total = () => Math.round(all.reduce((n, s) => n + +readFileSync(`/proc/${s.pid}/smaps_rollup`, 'utf8').match(/\nPss:\s+(\d+)/)[1], 0) / 102.4) / 10
    await sleep(1000)
    const fresh = total()
    await Promise.all(all.map(async (s) => {
      s.key = k.key
      for (let i = 0; i < 20; i++) {
        await s.send('GET', '/api/v1/boards/' + k.boards[50].id)
        await s.send('GET', '/api/v1/cards/' + k.boards[50].cards[i])
        await s.send('PATCH', '/api/v1/cards/' + k.boards[50].cards[i], { title: 'Another title ' + i })
      }
    }))
    const used = total(), before = all.map((s) => cpu(s.pid)).reduce((a, b) => a + b)
    await sleep(20000)
    save({ what, name, servers: COUNT, fresh, used, later: total(), idleCpu: (all.map((s) => cpu(s.pid)).reduce((a, b) => a + b) - before) / 20 })
    await Promise.all(all.map((s) => s.stop()))
  }
}
process.exit(0)
