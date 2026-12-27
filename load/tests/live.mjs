// Many people have the same board open, and somebody changes cards.
import { at, followers, median, memory, sleep, title } from '../lib.mjs'

export const about = 'Live updates: many people on one board'

export async function run(s, { boards }, { short, people = short ? 200 : 1000 }) {
  const board = boards[1000], changes = short ? 30 : 60, arrived = new Map()
  const stop = await followers(s, people, () => ({
    board: board.id,
    on: (text) => { for (const [n] of text.matchAll(/A change by somebody, number \d+/g)) arrived.get(n)?.push(performance.now()) },
  }))
  await sleep(500)
  const all = [], lasts = []
  for (let i = 0; i < changes; i++) {
    const t = title(), times = []
    arrived.set(t, times)
    const began = performance.now()
    await s.must('PATCH', '/api/v1/cards/' + board.cards[i], { title: t })
    for (let k = 0; times.length < people && k < 1000; k++) await sleep(5)
    if (times.length < people) throw new Error(`a change reached only ${times.length} of ${people}`)
    all.push(...times.map((x) => x - began))
    lasts.push(Math.max(...times) - began)
    arrived.delete(t)
    await sleep(50)
  }
  const out = { [`a change reaches half of ${people}`]: { ms: median(all) }, 'and everybody': { ms: median(lasts) }, 'memory with all of them': { mb: memory(s) } }
  stop()
  return out
}
