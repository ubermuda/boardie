import { lists, send, user } from '../lib.mjs'

export const ready = '/status.php'
const auth = { Authorization: 'Basic ' + Buffer.from(`${user.name}:${user.password}`).toString('base64'), 'OCS-APIRequest': 'true' }
export const setup = async () => {}
export const signIn = async () => {}
const api = '/index.php/apps/deck/api/v1.0/boards'

export async function createBoard(title) {
  const b = (await send('POST', api, { title, color: '5370ac' }, auth)).data, ids = []
  for (const s of (await send('GET', `${api}/${b.id}/stacks`, undefined, auth)).data) await send('DELETE', `${api}/${b.id}/stacks/${s.id}`, undefined, auth)
  for (const [order, l] of lists.entries()) ids.push((await send('POST', `${api}/${b.id}/stacks`, { title: l, order }, auth)).data.id)
  return { path: `/apps/deck/board/${b.id}`, id: b.id, lists: ids, at: {} }
}
let order = 0
export async function addCard(b, list, title, description) {
  const id = (await send('POST', `${api}/${b.id}/stacks/${b.lists[list]}/cards`, { title, type: 'plain', order: order++, description }, auth)).data.id
  b.at[id] = list
  return id
}
export async function moveCard(b, card, list) {
  await send('PUT', `${api}/${b.id}/stacks/${b.lists[b.at[card]]}/cards/${card}/reorder`, { order: 0, stackId: b.lists[list] }, auth)
  b.at[card] = list
}

export const ui = {
  list: '.stack', card: '.card', field: '#new-stack-input-main, .stack__card-add input',
  async signIn(page) { await page.locator('#user').fill(user.name); await page.locator('#password').fill(user.password); await page.keyboard.press('Enter') },
  open: (page, list) => page.locator('.stack').nth(list).getByRole('button', { name: 'Add card' }).click(),
}
