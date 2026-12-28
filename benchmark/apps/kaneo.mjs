import { base, lists, send, user } from '../lib.mjs'

export const ready = '/api/health'
const origin = { Origin: base }
let auth
export async function setup() { await send('POST', '/api/auth/sign-up/email', { email: user.email, name: user.name, password: user.password }, origin); await signIn() }
export async function signIn() { auth = { ...origin, Cookie: (await send('POST', '/api/auth/sign-in/email', { email: user.email, password: user.password }, origin)).cookie } }

let team
export async function createBoard(name) {
  team ??= (await send('POST', '/api/auth/organization/create', { name: 'Team', slug: 'team' }, auth)).data.id
  const p = (await send('POST', '/api/project', { name, workspaceId: team, icon: 'Layout', slug: name.slice(0, 3).toUpperCase() }, auth)).data
  const old = (await send('GET', `/api/column/${p.id}`, undefined, auth)).data, slugs = []
  for (const l of lists) slugs.push((await send('POST', `/api/column/${p.id}`, { name: l === 'Done' ? 'Finished' : l }, auth)).data.slug)
  for (const c of old) await send('DELETE', `/api/column/${c.id}`, undefined, auth)
  return { path: `/dashboard/workspace/${team}/project/${p.id}/board`, id: p.id, lists: slugs }
}
export const addCard = async (b, list, title, description) => (await send('POST', `/api/task/${b.id}`, { title, description, priority: 'no-priority', status: b.lists[list] }, auth)).data.id
export const moveCard = (b, card, list) => send('POST', '/api/task/reorder', { projectId: b.id, tasks: [{ id: card, position: 0, status: b.lists[list] }] }, auth)

export const ui = {
  list: '.bg-board-lane', card: '[data-task-id]', field: 'textarea[aria-label="Task title"]',
  async signIn(page) { await page.locator('input[autocomplete=email]').fill(user.email); await page.locator('input[type=password]').fill(user.password); await page.keyboard.press('Enter') },
  // Lists of more than 40 cards only have the ones on the screen, and new ones go to the end.
  async before(page, list) { await page.evaluate((l) => { const s = document.querySelectorAll('.bg-board-lane')[l].querySelector('.overflow-y-auto'); s.scrollTop = 1e9 }, list); await page.waitForTimeout(300) },
  open: (page, list) => page.locator('button[title="Add task"]').nth(list).click(),
}
