// Many people, each with a board of their own, who follow it and work at the same time.
// Requests go out at a fixed pace, so a server that can't keep up shows as waiting.
import { at, followers, median, memory, most, sleep, title } from '../lib.mjs'

export const about = 'Crowd: many people, each on their own board'

export async function run(s, _, { short, people = short ? 100 : 500, pace = short ? 150 : 300 }) {
  const boards = []
  for (let i = 0; i < people; i++) {
    const { id } = await s.must('POST', '/api/v1/boards', { name: `Board of person ${i}`, lists: ['Next', 'Doing', 'Done'] })
    const lists = (await s.must('GET', '/api/v1/boards/' + id)).lists, cards = []
    for (let k = 0; k < 10; k++) cards.push((await s.must('POST', `/api/v1/lists/${lists[k % 3].id}/cards`, { title: `Card ${k}` })).id)
    boards.push({ id, cards })
  }
  const stop = await followers(s, people, (i) => ({ board: boards[i].id }))
  await sleep(500)
  // One in five opens a board, two open a card, and two change one, each time somebody else.
  const ask = (n) => {
    const b = boards[(n * 37) % people], card = '/api/v1/cards/' + b.cards[n % 10]
    return n % 5 === 0 ? s.send('GET', '/api/v1/boards/' + b.id, undefined, { raw: true }) : n % 5 < 3 ? s.send('GET', card, undefined, { raw: true }) : s.send('PATCH', card, { title: title() })
  }
  const seconds = short ? 10 : 30, times = [], waiting = [], wrong = {}, began = performance.now()
  for (let n = 0; n < pace * seconds; n++) {
    const due = began + (n * 1000) / pace, early = due - performance.now()
    if (early > 1) await sleep(early)
    waiting.push(ask(n).then((r) => { if (r.status >= 300) wrong[r.status] = (wrong[r.status] ?? 0) + 1; times.push(performance.now() - due) }, (e) => { wrong[e.message] = (wrong[e.message] ?? 0) + 1 }))
  }
  await Promise.all(waiting)
  if (Object.keys(wrong).length) throw new Error('requests failed: ' + JSON.stringify(wrong))
  const out = { [`${pace} requests a second, half within`]: { ms: median(times) }, '99% within': { ms: at(times, 0.99), rough: true }, [`memory with ${people} people`]: { mb: memory(s) }, 'most memory': { mb: most(s) } }
  stop()
  return out
}
