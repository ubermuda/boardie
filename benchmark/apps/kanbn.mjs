import { base, lists, send, user } from '../lib.mjs'

export const ready = '/api/health'
const origin = { Origin: base }
let auth
export async function setup() { await send('POST', '/api/auth/sign-up/email', { email: user.email, name: user.name, password: user.password }, origin); await signIn() }
export async function signIn() { auth = { ...origin, Cookie: (await send('POST', '/api/auth/sign-in/email', { email: user.email, password: user.password }, origin)).cookie } }

let team
export async function createBoard(name) {
  team ??= (await send('GET', '/api/v1/workspaces', undefined, auth)).data.results[0]?.workspace.publicId ?? (await send('POST', '/api/v1/workspaces', { name: 'Team' }, auth)).data.publicId
  const b = (await send('POST', `/api/v1/workspaces/${team}/boards`, { name, lists: [], labels: [] }, auth)).data
  const ids = []
  for (const l of lists) ids.push((await send('POST', '/api/v1/lists', { name: l, boardPublicId: b.publicId }, auth)).data.publicId)
  return { path: `/boards/${b.publicId}`, id: b.publicId, lists: ids }
}
export const addCard = async (b, list, title, description) => (await send('POST', '/api/v1/cards', { title, description, listPublicId: b.lists[list], labelPublicIds: [], memberPublicIds: [], position: 'end' }, auth)).data.publicId
export const moveCard = (b, card, list) => send('PATCH', `/api/v1/cards/${card}`, { listPublicId: b.lists[list], index: 0 }, auth)

export const ui = {
  list: '[class*="group/list"]', card: '[data-card-id]', field: 'form #title',
  async signIn(page) { await page.locator('input[placeholder="Enter your email address"]').fill(user.email); await page.locator('input[type=password]').fill(user.password); await page.keyboard.press('Enter') },
  open: (page, list) => page.locator('[class*="group/list"]').nth(list).locator('button', { hasText: 'Add card' }).click(),
}
