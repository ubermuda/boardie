import { lists, send, sh, user } from '../lib.mjs'

export const ready = '/api/v1/info'
/** Vikunja runs as user 1000, and its documentation says to give it these folders. */
export function volumes(names) { for (const v of names) sh('docker', 'run', '--rm', '-v', `${v}:/v`, 'debian:bookworm-slim', 'chown', '1000', '/v') }
let auth
export const setup = async () => { await send('POST', '/api/v1/register', { username: user.name, email: user.email, password: user.password }); await signIn() }
export async function signIn() { auth = { Authorization: 'Bearer ' + (await send('POST', '/api/v1/login', { username: user.name, password: user.password })).data.token } }

export async function createBoard(title) {
  const p = (await send('PUT', '/api/v1/projects', { title }, auth)).data
  const view = p.views.find((v) => v.view_kind === 'kanban').id, at = `/api/v1/projects/${p.id}/views/${view}/buckets`
  const old = (await send('GET', at, undefined, auth)).data
  const ids = []
  for (const l of lists) ids.push((await send('PUT', at, { title: l }, auth)).data.id)
  await send('POST', `/api/v1/projects/${p.id}/views/${view}`, { ...p.views.find((v) => v.id === view), default_bucket_id: ids[0], done_bucket_id: 0 }, auth)
  for (const b of old) await send('DELETE', `${at}/${b.id}`, undefined, auth)
  return { path: `/projects/${p.id}/${view}`, id: p.id, view, lists: ids }
}
export const addCard = async (b, list, title, description) => (await send('PUT', `/api/v1/projects/${b.id}/tasks`, { title, description, bucket_id: b.lists[list] }, auth)).data.id
// Two requests, as the web app does: the list first, then the place in it.
let top = 65536
export async function moveCard(b, card, list) {
  await send('POST', `/api/v1/projects/${b.id}/views/${b.view}/buckets/${b.lists[list]}/tasks`, { task_id: card }, auth)
  await send('POST', `/api/v1/tasks/${card}/position`, { project_view_id: b.view, position: top *= 0.999 }, auth)
}

export const ui = {
  list: '.bucket:not(.new-bucket)', card: '.task-item', field: '.bucket-footer input',
  async signIn(page) { await page.locator('#username').fill(user.name); await page.locator('#password').fill(user.password); await page.keyboard.press('Enter') },
  open: (page, list) => page.locator('.bucket:not(.new-bucket)').nth(list).locator('.bucket-footer button').click(),
}
