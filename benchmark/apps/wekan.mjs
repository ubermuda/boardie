import { base, lists, send, user } from '../lib.mjs'

export const ready = '/sign-in'
let auth
export const setup = async () => { await send('POST', '/users/register', { username: user.name, email: user.email, password: user.password }); await signIn() }
export async function signIn() { auth = { Authorization: 'Bearer ' + (await send('POST', '/users/login', { username: user.name, password: user.password })).data.token } }

export async function createBoard(title) {
  const b = (await send('POST', '/api/boards', { title }, auth)).data
  const ids = []
  for (const l of lists) ids.push((await send('POST', `/api/boards/${b._id}/lists`, { title: l, swimlaneId: b.defaultSwimlaneId }, auth)).data._id)
  return { path: `/b/${b._id}/${title.toLowerCase()}`, id: b._id, lane: b.defaultSwimlaneId, lists: ids, at: {} }
}
export async function addCard(b, list, title, description) {
  const id = (await send('POST', `/api/boards/${b.id}/lists/${b.lists[list]}/cards`, { title, description, swimlaneId: b.lane }, auth)).data._id
  b.at[id] = list
  return id
}
// WeKan only takes a change to a card together with the card's current revision, so a
// script has to read the card first.
export async function moveCard(b, card, list) {
  const path = `/api/boards/${b.id}/lists/${b.lists[b.at[card]]}/cards/${card}`
  const { etag } = await send('GET', path, undefined, auth)
  await send('PUT', path, { newBoardId: b.id, newSwimlaneId: b.lane, newListId: b.lists[list] }, { ...auth, 'If-Match': etag })
  b.at[card] = list
}

export const ui = {
  list: '.js-list:not(.js-list-composer)', card: '.js-minicard', field: '.js-card-title', submit: 'Control+Enter', // Enter alone adds a line, unless you change a setting
  async signIn(page) { await page.goto(base + '/sign-in'); await page.locator('#at-field-username_and_email').fill(user.name); await page.locator('#at-field-password').fill(user.password); await page.locator('#at-btn').click() },
  open: (page, list) => page.locator('.js-list:not(.js-list-composer)').nth(list).locator('.js-add-card').first().click(),
}
