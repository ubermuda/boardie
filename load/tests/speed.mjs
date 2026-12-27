// How long one person waits for each thing, with nobody else there.
import { median, memory, title } from '../lib.mjs'

export const about = 'Speed: what one person waits for'

export async function run(s, { boards, full }, { short }) {
  const large = boards[1000], small = boards[50], times = short ? 100 : 300, out = {}
  const measure = async (name, task) => {
    const all = []
    for (let i = -10; i < times; i++) { // the first ones warm up
      const t = performance.now(), r = await task(i + 10)
      if (r.status >= 300) throw new Error(`${name}: ${r.status} ${r.text}`)
      if (i >= 0) all.push(performance.now() - t)
    }
    out[name] = { ms: median(all) }
  }
  await measure('open a board, 1,000 cards', () => s.send('GET', '/api/v1/boards/' + large.id, undefined, { raw: true }))
  await measure('open a board, 50 cards', () => s.send('GET', '/api/v1/boards/' + small.id, undefined, { raw: true }))
  await measure('open a full card', () => s.send('GET', '/api/v1/cards/' + full, undefined, { raw: true }))
  await measure('change a card', (i) => s.send('PATCH', '/api/v1/cards/' + large.cards[i], { title: title() }))
  await measure('move a card', (i) => s.send('POST', `/api/v1/cards/${large.cards[i]}/move`, { listId: large.lists[(i + 1) % 5] }))
  await measure('add a card', (i) => s.send('POST', `/api/v1/lists/${small.lists[i % 5]}/cards`, { title: title() }))
  await measure('find cards by text', () => s.send('GET', '/api/v1/cards?text=normal', undefined, { raw: true }))
  await measure('read a board over MCP', async () => { const r = await s.mcp('get_board', { boardId: large.id }); return r.json?.result?.isError || !r.json?.result ? { status: 500, text: r.text } : r })
  out['memory afterwards'] = { mb: memory(s) }
  return out
}
