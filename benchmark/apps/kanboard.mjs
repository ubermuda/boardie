import { lists, send } from '../lib.mjs'

export const ready = '/login'
const auth = { Authorization: 'Basic ' + Buffer.from('jsonrpc:only-for-this-benchmark').toString('base64') }
async function call(method, params) {
  const { data } = await send('POST', '/jsonrpc.php', { jsonrpc: '2.0', id: 1, method, params }, auth)
  if (data.error || data.result === false) throw new Error(`${method}: ${JSON.stringify(data)}`)
  return data.result
}
export const setup = async () => {}
export const signIn = async () => {}

export async function createBoard(name) {
  const id = await call('createProject', { name, owner_id: 1 })
  for (const c of await call('getColumns', [id])) await call('removeColumn', [c.id])
  const ids = []
  for (const l of lists) ids.push(await call('addColumn', [id, l]))
  const lane = (await call('getActiveSwimlanes', [id]))[0].id
  return { path: `/board/${id}`, id, lane, lists: ids }
}
export const addCard = (b, list, title, description) => call('createTask', { title, project_id: b.id, column_id: b.lists[list], description, swimlane_id: b.lane })
export const moveCard = (b, card, list) => call('moveTaskPosition', { project_id: b.id, task_id: card, column_id: b.lists[list], position: 1, swimlane_id: b.lane })

export const ui = {
  list: '.board-task-list.board-column-expanded', card: '.task-board', field: '#form-title',
  async signIn(page) { await page.locator('#form-username').fill('admin'); await page.locator('#form-password').fill('admin'); await page.keyboard.press('Enter') },
  open: (page, list) => page.locator('.board-column-expanded-header').nth(list).locator('.board-add-icon a').first().click(),
}
