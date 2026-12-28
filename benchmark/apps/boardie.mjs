import { lists, send, user } from '../lib.mjs'

export const ready = '/healthz'
let auth
export const setup = async () => { await send('POST', '/api/v1/setup', { email: user.email, password: user.password }); await signIn() }
export async function signIn() { auth = { Cookie: (await send('POST', '/api/v1/session', { email: user.email, password: user.password })).cookie } }

export async function createBoard(name) {
  const { data } = await send('POST', '/api/v1/boards', { name, lists }, auth)
  const b = (await send('GET', `/api/v1/boards/${data.id}`, undefined, auth)).data
  return { path: `/b/${data.code}`, id: data.id, lists: b.lists.map((l) => l.id) }
}
export const addCard = async (b, list, title, description) => (await send('POST', `/api/v1/lists/${b.lists[list]}/cards`, { title, description }, auth)).data.id
export const moveCard = (b, card, list) => send('POST', `/api/v1/cards/${card}/move`, { listId: b.lists[list], first: true }, auth)

export const ui = {
  list: '[data-list]', card: '[data-card]', field: '.draft input',
  async signIn(page) {
    await page.locator('input[type=email]').fill(user.email)
    await page.locator('input[type=password]').fill(user.password)
    await page.keyboard.press('Enter')
    // Asked once, on a new install.
    await page.locator('#wn').fill('Sam', { timeout: 4000 }).then(() => page.keyboard.press('Enter')).catch(() => {})
    await page.getByRole('button', { name: 'Open your boards' }).click({ timeout: 3000 }).catch(() => {})
  },
  open: (page, list) => page.locator('[data-list]').nth(list).locator('.add').click(),
}
