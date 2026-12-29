// Checks that nobody misses an event, gets one twice, or gets one of somebody else, while many others
// come and go, and while people are put on a board and taken off it. It uses the data that hosted.mjs
// made in PostgreSQL, where person i is on the boards i + 1 to i + 3.
//   POSTGRES=postgres://postgres@127.0.0.1:5432 SEED=hosted_seed node churn.mjs zig 20
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { setTimeout as sleep } from 'node:timers/promises'
import { follow, start } from './lib.mjs'

const [name, seconds = 20] = process.argv.slice(2), db = 'boardie_churn' + (process.env.PORT ?? ''), address = process.env.POSTGRES
const sql = (db, text) => execFileSync('psql', [`${address}/${db}?sslmode=disable`, '-qAtv', 'ON_ERROR_STOP=1'], { input: text }).toString().trim()
sql('postgres', `DROP DATABASE IF EXISTS ${db} WITH (FORCE);\nCREATE DATABASE ${db} TEMPLATE ${process.env.SEED ?? 'hosted_seed'};`)
const uuid = (k, n) => createHash('md5').update(k + n).digest('hex').replace(/(.{8})(.{4})(.{4})(.{4})/, '$1-$2-$3-$4-')
const key = (i) => ({ Authorization: `Bearer kb_person${String(i).padStart(36, '0')}` })
const s = await start(name, +(process.env.PORT ?? 8421), { env: { GOMEMLIMIT: '1000MiB', BOARDIE_DATABASE_URL: `${address}/${db}?sslmode=disable` } })
const must = async (...x) => { const r = await s.send(...x); if (r.status >= 300) throw new Error(`${x[0]} ${x[1]}: ${r.status} ${r.text}`); return r }
const login = await must('POST', '/api/v1/session', { email: 'sam@example.com', password: 'correct horse battery' })
const sam = { headers: { Cookie: login.headers['set-cookie'].map((c) => c.split(';')[0]).join('; '), 'Sec-Fetch-Site': 'same-origin' } }
const first = sql(db, `SELECT id FROM boards WHERE name = 'First'`), card = sql(db, `SELECT id FROM cards WHERE board_id = '${first}' LIMIT 1`)

const PEOPLE = 300, wrong = [], people = []
for (let i = 1; i <= PEOPLE; i++) {
  const p = { i, on: new Set([i + 1, i + 2, i + 3].map((n) => uuid('board', n))), got: [], shared: [], open: false }
  people.push(p)
  follow(s, '', (e) => {
    p.open = true
    if (e.event === 'reset') wrong.push(`${i} had to start over`)
    if (e.event !== 'change') return
    const x = JSON.parse(e.data)
    if (x.boardId === first) p.shared.push(x)
    else if (x.boardId && !p.on.has(x.boardId)) wrong.push(`${i} heard of a board of others`)
    else if (x.boardId) p.got.push(x)
  }, key(i))
}
while (!people.every((p) => p.open)) await sleep(20)

let running = true, edits = 0, visits = 0, turns = 0
const made = new Map() // board: the titles
const edit = async (w) => {
  for (let n = 0; running; n++) {
    const i = 2 + ((n * 7 + w * 41) % PEOPLE), board = uuid('board', i), title = `${w}-${n}`
    await must('PATCH', '/api/v1/cards/' + uuid('card', `${i}-${1 + n % 50}`), { title }, { headers: key(i - 1) })
    if (!made.has(board)) made.set(board, new Set())
    made.get(board).add(title)
    edits++
  }
}
const visit = async (w) => {
  while (running) {
    const leave = follow(s, '', () => {}, key(1 + Math.floor(Math.random() * 9000)))
    visits++
    await sleep(Math.random() * 100)
    leave()
  }
}
// Each is put on the first board, sees one change, and is taken off again before the next.
const share = async () => {
  for (let n = 0; running; n++, turns++) {
    const p = people[n % PEOPLE], who = `/api/v1/boards/${first}/people/${uuid('person', p.i)}`
    await must('PUT', who, { role: 'write' }, sam)
    await must('PATCH', '/api/v1/cards/' + card, { title: `yes ${p.i} ${n}` }, sam)
    await must('DELETE', who, undefined, sam)
    await must('PATCH', '/api/v1/cards/' + card, { title: `no ${n}` }, sam)
    p.turns = (p.turns ?? 0) + 1
  }
}
const all = [...Array.from({ length: 8 }, (_, w) => edit(w)), ...Array.from({ length: 40 }, (_, w) => visit(w)), share()]
await sleep(seconds * 1000)
running = false
await Promise.all(all)
await sleep(1500)
for (const p of people) {
  const titles = p.got.filter((e) => e.type === 'card.updated').map((e) => e.title), want = [...p.on].reduce((n, b) => n + (made.get(b)?.size ?? 0), 0)
  if (titles.length !== want) wrong.push(`${p.i} heard ${titles.length} of ${want}`)
  if (p.got.some((e, k) => k && e.seq <= p.got[k - 1].seq)) wrong.push(`${p.i} heard them out of order`)
  const said = p.shared.map((e) => e.type === 'card.updated' ? e.title.split(' ').slice(0, 2).join(' ') : e.type).join(), turn = `board.shared,yes ${p.i},board.removed`
  // Somebody who is off the board again before the server looks only hears that.
  if (said.replaceAll(turn, 'board.removed') !== Array(p.turns ?? 0).fill('board.removed').join()) wrong.push(`${p.i} was put on the board ${p.turns ?? 0} times and heard: ${said.slice(0, 300)}`)
}
console.log(`${name}: ${edits} edits, ${visits} came and went, ${turns} times on and off a board, ${wrong.length} wrong`)
for (const w of wrong.slice(0, 10)) console.log('  ' + w)
await s.stop()
sql('postgres', `DROP DATABASE ${db} WITH (FORCE);`)
process.exit(wrong.length > 0 ? 1 : 0)
