import { lists, send, user } from '../lib.mjs'

export const ready = '/'
let auth
/** The first person to sign in accepts the terms. */
export async function setup() {
  const asked = await signIn().catch((e) => e.data)
  const { signature } = (await send('GET', '/api/terms')).data.item
  await send('POST', '/api/access-tokens/accept-terms', { pendingToken: asked.pendingToken, signature })
  await signIn()
}
export async function signIn() { auth = { Authorization: 'Bearer ' + (await send('POST', '/api/access-tokens', { emailOrUsername: user.email, password: user.password })).data.item } }

let places = {}
export async function createBoard(name) {
  const project = (await send('POST', '/api/projects', { type: 'private', name }, auth)).data.item
  const board = (await send('POST', `/api/projects/${project.id}/boards`, { position: 65536, name }, auth)).data.item
  const ids = []
  for (const [i, l] of lists.entries()) ids.push((await send('POST', `/api/boards/${board.id}/lists`, { type: 'active', position: 65536 * (i + 1), name: l }, auth)).data.item.id)
  return { path: `/boards/${board.id}`, id: board.id, lists: ids }
}
export async function addCard(b, list, name, description) {
  const l = b.lists[list], position = places[l] = (places[l] ?? 0) + 65536
  return (await send('POST', `/api/lists/${l}/cards`, { type: 'project', position, name, description }, auth)).data.item.id
}
// Always to the top, halfway to the first card, as the web app does.
let top = 65536
export const moveCard = (b, card, list) => send('PATCH', `/api/cards/${card}`, { listId: b.lists[list], position: top *= 0.999 }, auth)

export const ui = {
  list: '[data-rbd-draggable-id^="list:"]', card: '[data-rbd-draggable-id^="card:"]', field: 'textarea',
  async signIn(page) { await page.locator('input[name=emailOrUsername]').fill(user.email); await page.locator('input[type=password]').fill(user.password); await page.keyboard.press('Enter') },
  open: (page, list) => page.locator('[data-rbd-draggable-id^="list:"]').nth(list).locator('button[class*=addCardButton]').first().click(),
}
