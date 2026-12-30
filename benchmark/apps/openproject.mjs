import { readFileSync, writeFileSync } from 'node:fs'
import { send, Stack } from '../lib.mjs'

export const ready = '/health_checks/default'
let auth
export async function setup() {
  const token = new Stack('openproject').compose('exec', '-T', 'cron', 'bundle', 'exec', 'rails', 'runner', `puts "TOKEN=" + Token::API.create!(user: User.find_by!(login: "admin"), data: { token_name: "bench" }).plain_value`)
  writeFileSync('out/openproject.token', /TOKEN=(\S+)/.exec(token)[1])
  await signIn()
}
export async function signIn() { auth = { Authorization: 'Basic ' + Buffer.from('apikey:' + readFileSync('out/openproject.token', 'utf8')).toString('base64') } }
const href = (path) => ({ href: '/api/v3/' + path })

export async function createBoard(name) {
  const p = (await send('POST', '/api/v3/projects', { name, identifier: name.toLowerCase() }, auth)).data
  const statuses = (await send('GET', '/api/v3/statuses', undefined, auth)).data._embedded.elements
  const ids = ['New', 'In progress', 'On hold', 'Rejected', 'Closed'].map((n) => statuses.find((s) => s.name === n).id)
  const type = (await send('GET', `/api/v3/projects/${p.id}/types`, undefined, auth)).data._embedded.elements.find((t) => t.name === 'Task').id
  const queries = []
  for (const s of ids) queries.push((await send('POST', '/api/v3/queries', {
    name: statuses.find((x) => x.id === s).name, public: true,
    filters: [{ _links: { filter: href('queries/filters/status'), operator: href('queries/operators/='), values: [href(`statuses/${s}`)] } }],
    _links: { project: href(`projects/${p.id}`), sortBy: [href('queries/sort_bys/manualSorting-asc'), href('queries/sort_bys/id-asc')] },
  }, auth)).data.id)
  const grid = (await send('POST', '/api/v3/grids', {
    name, rowCount: 1, columnCount: 5, options: { type: 'action', attribute: 'status' },
    widgets: queries.map((q, i) => ({ _type: 'GridWidget', identifier: 'work_package_query', startRow: 1, endRow: 2, startColumn: i + 1, endColumn: i + 2, options: { queryId: q, filters: [{ status: { operator: '=', values: [String(ids[i])] } }] } })),
    _links: { scope: { href: `/projects/${p.identifier}/boards` } },
  }, auth)).data
  return { path: `/projects/${p.identifier}/boards/${grid.id}`, id: p.id, type, lists: ids, queries }
}
export const addCard = async (b, list, subject, raw) => (await send('POST', `/api/v3/projects/${b.id}/work_packages?notify=false`, { subject, description: { format: 'markdown', raw }, _links: { type: href(`types/${b.type}`), status: href(`statuses/${b.lists[list]}`) } }, auth)).data.id
// Three requests, as the web app needs: the current version, the list, and the place in it. -1 would mean: no place of its own.
let top = 0
export async function moveCard(b, card, list) {
  const { lockVersion } = (await send('GET', `/api/v3/work_packages/${card}`, undefined, auth)).data
  await send('PATCH', `/api/v3/work_packages/${card}?notify=false`, { lockVersion, _links: { status: href(`statuses/${b.lists[list]}`) } }, auth)
  await send('PATCH', `/api/v3/queries/${b.queries[list]}/order`, { delta: { [card]: top -= 8192 } }, auth)
}

export const ui = {
  list: '.op-board-list', card: 'wp-single-card', field: '#wp-new-inline-edit--field-subject',
  async signIn(page) {
    await page.locator('#username').last().fill('admin')
    await page.locator('#password').last().fill('correct horse battery')
    await page.keyboard.press('Enter')
    // Copy the session to the timing browser only after login has finished.
    await page.waitForURL('**/projects/small/boards/**')
  },
  async open(page, list) { await page.locator('.op-board-list').nth(list).locator('.op-board-list--add-button').click(); await page.getByText('Add new card').first().click() },
}
