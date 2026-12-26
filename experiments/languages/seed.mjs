// Fills an install once, with the Go server. Every server then starts from a copy of it. Other servers
// keep sessions in their own way, so each one that is named signs in once:
//   node seed.mjs zig
import { cpSync, rmSync } from 'node:fs'
import { out, remember, start } from './lib.mjs'

rmSync(out + '/seed', { recursive: true, force: true })
const s = await start('go', 8200, { data: out + '/filling' })
const must = async (...a) => { const r = await s.send(...a); if (r.status >= 300) throw new Error(`${a[0]} ${a[1]}: ${r.status} ${r.text}`); return r }
await must('POST', '/api/v1/setup', { email: 'sam@example.com', password: 'correct horse battery' })
const signed = await must('POST', '/api/v1/session', { email: 'sam@example.com', password: 'correct horse battery' })
const cookie = signed.headers['set-cookie'].map((c) => c.split(';')[0]).join('; '), as = { headers: { Cookie: cookie } }
await must('PATCH', '/api/v1/settings/sign-in', { localSignIn: 'ask' }, as)
const agent = (await must('POST', '/api/v1/agents', { name: 'Robin' }, as)).json
s.key = agent.key
const words = 'with a title of a normal length that sometimes needs one more line than the others do'.split(' '), boards = {}
for (const size of [50, 1000, 5000]) {
  const made = (await must('POST', '/api/v1/boards', { name: `Board of ${size}`, lists: ['Ideas', 'Next', 'Doing', 'Review', 'Done'] })).json
  const b = (await must('GET', '/api/v1/boards/' + made.id)).json, cards = []
  for (let i = 0; i < size; i++) cards.push((await must('POST', `/api/v1/lists/${b.lists[i % 5].id}/cards`, { title: `Card ${String(i).padStart(4, '0')} ${words.slice(0, 4 + (i * 7) % 11).join(' ')}`, description: i % 3 ? 'What has to happen before this card is finished.' : '' })).json)
  boards[size] = { id: made.id, code: made.code, lists: b.lists.map((l) => l.id), cards: cards.map((c) => c.id), codes: cards.map((c) => c.code) }
}
// One card with a lot on it.
const full = boards[1000].cards[7]
await must('PATCH', '/api/v1/cards/' + full, { description: '## What to do\n\n' + 'Some **text** with a [link](https://example.com) in it.\n'.repeat(40) })
for (let k = 0; k < 2; k++) {
  const c = (await must('POST', `/api/v1/cards/${full}/checklists`, { name: `Steps ${k}` })).json
  for (let i = 0; i < 10; i++) { const t = (await must('POST', `/api/v1/checklists/${c.id}/items`, { text: `Step ${i}` })).json; if (i % 2) await must('PATCH', '/api/v1/items/' + t.id, { done: true }) }
}
for (let i = 0; i < 20; i++) await must('POST', `/api/v1/cards/${full}/comments`, { text: `A comment of a normal length, number ${i}. It says what happened, and what is next.` })
await s.stop()
cpSync(out + '/filling', out + '/seed', { recursive: true })
const cookies = {}
for (const name of process.argv.slice(2)) {
  const o = await start(name, 8200, { data: out + '/filling' })
  const r = await o.send('POST', '/api/v1/session', { email: 'sam@example.com', password: 'correct horse battery' })
  cookies[name] = r.headers['set-cookie'].map((c) => c.split(';')[0]).join('; ')
  await o.stop()
  cpSync(out + '/filling', out + '/seed', { recursive: true })
}
remember({ boards, cookie, cookies, key: agent.key, full })
process.exit(0)
