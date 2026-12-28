import { base, lists, send, sh, Stack, user } from '../lib.mjs'

export const ready = '/api/v1/'
let auth
export async function setup() {
  new Stack('taiga').compose('exec', '-T', '-e', `DJANGO_SUPERUSER_PASSWORD=${user.password}`, 'back', 'python', 'manage.py', 'createsuperuser', '--noinput', '--username', user.name, '--email', user.email)
  await signIn()
}
export async function signIn() { auth = { Authorization: 'Bearer ' + (await send('POST', '/api/v1/auth', { type: 'normal', username: user.name, password: user.password })).data.auth_token } }

export async function createBoard(name) {
  const p = (await send('POST', '/api/v1/projects', { name, description: name, creation_template: 2 }, auth)).data
  const old = (await send('GET', `/api/v1/userstory-statuses?project=${p.id}`, undefined, auth)).data, ids = []
  for (const [i, l] of lists.entries()) ids.push((await send('POST', '/api/v1/userstory-statuses', { name: l + '.', project: p.id, color: '#5370ac', order: 10 + i }, auth)).data.id)
  for (const s of old) await send('DELETE', `/api/v1/userstory-statuses/${s.id}?moveTo=${ids[0]}`, undefined, auth)
  return { path: `/project/${p.slug}/kanban`, id: p.id, lists: ids }
}
export const addCard = async (b, list, subject, description) => (await send('POST', '/api/v1/userstories', { project: b.id, subject, description, status: b.lists[list] }, auth)).data.id
export const moveCard = async (b, card, list) => { await send('POST', '/api/v1/userstories/bulk_update_kanban_order', { project_id: b.id, status_id: b.lists[list], bulk_userstories: [card] }, auth) }

export const ui = {
  list: '.taskboard-column', card: 'tg-card', field: 'input[name=subject]', button: '#submitButton',
  async signIn(page) { await page.waitForTimeout(2500); await page.goto(base + '/login'); await page.locator('input[name=username]').fill(user.name); await page.locator('input[name=password]').fill(user.password); await page.keyboard.press('Enter') },
  // Cards outside the screen stay empty until somebody scrolls to them, so new ones go on top, as the form offers.
  before: (page) => page.waitForTimeout(1500), // the last window closes slowly, and one opened before that adds nothing
  async open(page, list) { await page.locator('button[title="Add new user story"]').nth(list).click(); await page.locator('.lightbox.open label', { hasText: 'on top' }).click() },
}
