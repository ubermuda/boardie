// Everything that happens in a normal day, for as long as wanted, on data that stays the same size:
// each card that is added is also deleted. Memory may rise at first and has to stay level then.
import { randomBytes } from 'node:crypto'
import { followers, follow, median, memory, signIn, sleep, title, upload } from '../lib.mjs'

export const about = 'Memory growth: hours of use in a few minutes'
export const together = true

export async function run(s, { boards }, { short, minutes = short ? 3 : 30, say }) {
  const large = boards[1000], me = { headers: { Cookie: await signIn(s), 'Sec-Fetch-Site': 'same-origin' }, key: '' }
  const until = performance.now() + minutes * 60_000, wrong = {}, held = []
  let calls = 0
  const count = (what) => { wrong[what] = (wrong[what] ?? 0) + 1 }
  const call = async (method, path, ...rest) => {
    const r = await s.send(method, path, ...rest)
    calls++
    if (r.status >= 400) count(`${method} ${path.replace(/[0-9a-f-]{36}/, '*')} ${r.status}`)
    return r
  }
  const every = async (ms, task) => { while (performance.now() < until) { await task().catch((e) => count(e.message)); await sleep(ms) } }

  let n = 0
  const file = randomBytes(300_000)
  const card = async () => {
    const i = n++, id = (await call('POST', `/api/v1/lists/${large.lists[0]}/cards`, { title: title(), description: 'text '.repeat((i % 7) * 100) })).json?.id
    if (!id) return
    const path = '/api/v1/cards/' + id
    for (let k = 0; k < 4; k++) {
      await call('PATCH', path, { title: title() })
      await call('POST', path + '/working', {}, me)
      await call('POST', path + '/comments', { text: 'word '.repeat(k * 100 + 1) })
      await call('GET', path)
    }
    await call('POST', path + '/move', { listId: large.lists[1] })
    if (i % 10 === 0) { calls++; const r = await upload(s, id, file); if (r.status >= 300) count(`adding a file ${r.status}`) }
    await call('POST', path + '/archive')
    await call('DELETE', path, undefined, me)
  }
  // People come and go all the time.
  const people = short ? 50 : 200, stay = await followers(s, people)
  const visitors = []
  const jobs = Array.from({ length: 4 }, () => every(short ? 0 : 20, card)) // a short run needs as much work as fits
  jobs.push(every(100, async () => { visitors.push(follow(s, n % 2 ? {} : { board: large.id })); if (visitors.length > 20) visitors.shift()() }))
  jobs.push(every(500, () => call('GET', '/api/v1/boards/' + large.id, undefined, { raw: true })))
  jobs.push(every(2000, async () => { calls++; const r = await s.mcp('get_board', { boardId: boards[50].id }, { raw: true }); if (r.status >= 300) count(`MCP ${r.status}`) }))
  jobs.push(every(minutes * 60_000 / 60, async () => held.push(memory(s))))
  jobs.push((async () => { while (performance.now() + 60_000 < until) { await sleep(60_000); say(`${memory(s).toFixed(0)} MB after ${calls} calls`) } })())
  await Promise.all(jobs)
  stay()
  visitors.forEach((stop) => stop())
  if (Object.keys(wrong).length) throw new Error('requests failed: ' + JSON.stringify(wrong))
  const third = Math.floor(held.length / 3), middle = median(held.slice(third, 2 * third)), end = median(held.slice(2 * third))
  return {
    [`memory in the last third of ${minutes} min`]: { mb: end },
    // Too short a run still warms up, and says nothing about growth.
    ...(minutes >= 10 && { 'more than in the middle third': { mb: end - middle, limit: Math.max(5, middle * 0.1) } }),
    calls: { count: calls },
  }
}
