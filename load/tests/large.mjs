// Many large files and texts at the same time. The server has to stay under 400 MB, and give
// everybody the right answer.
import { randomBytes } from 'node:crypto'
import { forget, many, megabyte, most, sleep, upload } from '../lib.mjs'

export const about = 'Large files and boards: how much memory they take'
const limit = 400

export async function run(s, { boards }, { short }) {
  const card = boards[50].cards[0], out = {}
  const measure = async (name, n, right, task) => {
    await sleep(short ? 500 : 2000)
    forget(s)
    const answers = await many(n, task), wrong = Object.keys(answers).filter((a) => !right.includes(+a))
    if (wrong.length) throw new Error(`${name}: ${JSON.stringify(answers)}`)
    out[`${name}, ${n} at once`] = { mb: most(s), limit }
  }
  const add = async (bytes) => { const r = await upload(s, card, bytes); if (r.status >= 300) throw new Error(`adding a file: ${r.status} ${r.text}`); return r.json.id }
  const status = async (r) => (await r).status
  const times = (n) => (short ? Math.ceil(n / 4) : n)
  const raw = { raw: true }

  const huge = randomBytes(24 * megabyte), id = await add(huge)
  await measure('add a file of 24 MB', times(30), [200, 201], () => status(upload(s, card, huge, raw)))
  await measure('get a file of 24 MB', times(100), [200], () => status(s.send('GET', `/api/v1/attachments/${id}/file`, undefined, raw)))
  // One byte that text doesn't have makes it a file that agents get as base64.
  const agents = await add(Buffer.concat([Buffer.from([0]), randomBytes(2.9 * megabyte)]))
  await measure('read a file of 2.9 MB over MCP', times(60), [200], () => status(s.mcp('get_attachment', { attachmentId: agents }, raw)))
  await measure('a description of 190 KB', times(100), [200], (i) => status(s.send('PATCH', '/api/v1/cards/' + boards[50].cards[i % 50], { description: String(i).padEnd(190_000, ' text') }, raw)))

  const { id: board } = await s.must('POST', '/api/v1/boards', { name: 'Long texts', lists: ['One'] })
  const list = (await s.must('GET', '/api/v1/boards/' + board)).lists[0].id
  for (let i = 0; i < 24; i++) await s.must('POST', `/api/v1/lists/${list}/cards`, { title: `Long text ${i}`, description: 'd'.repeat(190_000) })
  // Too many at once wait, and some may be told to try again.
  await measure('a board with 4.5 MB of text', times(40), [200, 503], () => status(s.send('GET', `/api/v1/boards/${board}?include=descriptions`, undefined, raw)))
  await measure('the same over MCP', times(40), [200, 503], () => status(s.mcp('get_board', { boardId: board, descriptions: true }, raw)))
  return out
}
