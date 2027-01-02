// Everything a person can do on a board. Each action says what the screen
// shows at once, and what the server is asked to save.
import { ApiError, call, Unreachable } from './api'
import { sorted } from './labels'
import { canEdit, change, filter, showing, imagine, loadBoard, problem, session, shownAgents, shownBoard, shownBoards, shownCard, type Edit } from './store'
import { given, keyOf } from './filters'
import { staying } from './router'
import { toast } from './toast'
import type { ActorRef, Agent, Attachment, Board, Card, Item, List, Member } from './types'

const now = () => new Date().toISOString()

/** A UUIDv7: random, but in order of creation. */
export function newId(): string {
  const b = crypto.getRandomValues(new Uint8Array(16))
  let t = Date.now()
  for (let i = 5; i >= 0; i--) { b[i] = t % 256; t = Math.floor(t / 256) }
  b[6] = b[6]! & 0x0f | 0x70
  b[8] = b[8]! & 0x3f | 0x80
  const h = [...b].map((x) => x.toString(16).padStart(2, '0')).join('')
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-${h.slice(12, 16)}-${h.slice(16, 20)}-${h.slice(20)}`
}

interface Placed { id: string; position: string }
interface Spot { position: string; body: { after?: string; first?: boolean } }

/** A place between two others, or at an end. The server's answer soon replaces it, so it may be longer than one of the server. */
export function between(a = '', b?: string): string {
  // V is halfway through the digits and letters that the server uses. The more zeros before it, the closer it is to the first one.
  for (let c = a; c.length <= Math.max(a.length, b?.length ?? 0); c += '0') if (!b || c + 'V' < b) return c + 'V'
  return a || 'V' // equal neighbors can't be split
}

/** Where something goes at an index among its siblings, which don't include it. */
export function spot(siblings: Placed[], index: number): Spot {
  const i = index < 0 || index > siblings.length ? siblings.length : index
  const before = siblings[i - 1], after = siblings[i], position = between(before?.position, after?.position)
  if (i === siblings.length) return { position, body: {} }
  return { position, body: before ? { after: before.id } : { first: true } }
}

/** Somebody, or an agent of whoever is asking, as the one a card is assigned to. */
export const refTo = (p: Omit<Member, 'role'>): ActorRef => ({ automated: false, name: p.name, personId: p.id, color: p.color, picture: p.picture })
export const agentRef = (a: Agent): ActorRef => { const me = session.value.person!; return { automated: true, name: a.name, personId: me.id, for: me.name, agentId: a.id, color: a.color, icon: a.icon } }

const board = (id: string) => shownBoard(id).peek()
const cardsOf = (boardId: string, listId: string, except?: string) => (board(boardId)?.cards.get(listId) ?? []).filter((c) => c.id !== except)

/* Boards */

export const boardColors = ['blue', 'plum', 'forest', 'coral', 'yellow', 'teal', 'lime', 'rose'] as const
export const listColors = ['none', 'sky', 'lime', 'amber', 'rose', 'lilac'] as const

/** `refused` is told when it couldn't be saved. */
export function createBoard(name: string, refused: () => void): string {
  const id = newId(), listIds = [newId(), newId(), newId()], names = ['To do', 'Doing', 'Done']
  const color = boardColors[(shownBoards.peek()?.length ?? 0) % boardColors.length]!
  const b: Board = { id, code: '', name, color, createdAt: now(), cardFront: '-description checklist comments -attachments due', dueSoon: 7, labels: [], labelPlace: 'under', views: [] }
  let last = ''
  const alone = { role: 'admin' as const, people: [{ ...session.peek().person!, role: 'admin' as const }] }
  const undo = imagine({
    seq: 0, board: b, cards: [], ...alone,
    lists: listIds.map((lid, i) => ({ id: lid, boardId: id, name: names[i]!, color: 'none', cardLimit: 0, showLast: i === 2 ? 20 : 0, showDays: false, done: i === 2, collapsed: false, position: last = between(last) })),
  })
  change('The board', [{ kind: 'board', id, make: { ...b, ...alone, cardsPerList: [0, 0, 0] } }], () => call('POST', '/boards', { id, name, color, listIds })).then((ok) => { if (!ok) { refused(); undo() } })
  return id
}

/** Creates a board with a code the person chose, which has to be free. */
export async function createBoardAs(name: string, code: string): Promise<string> {
  const { id } = (await call<Board>('POST', '/boards', { name, code })).data
  await loadBoard(id)
  return id
}

export const updateBoard = (id: string, set: Partial<Pick<Board, 'name' | 'color' | 'cardFront' | 'dueSoon' | 'labelPlace'>>) =>
  change(set.name ? 'The new name' : set.color ? 'The color' : 'What cards show', [{ kind: 'board', id, set }], () => call('PATCH', '/boards/' + id, set))

export function archiveBoard(id: string) {
  if (!canEdit()) return
  change('Archiving the board', [{ kind: 'board', id, set: { archivedAt: now() } }], () => call('POST', `/boards/${id}/archive`))
  toast('Board archived', 'archived', () => { change('Restoring the board', [{ kind: 'board', id, set: { archivedAt: undefined } }], () => call('POST', `/boards/${id}/restore`)) }, id)
}

/* Lists */

export function createList(boardId: string, name: string) {
  const id = newId(), at = spot(board(boardId)?.lists ?? [], -1)
  const l: List = { id, boardId, name, color: 'none', cardLimit: 0, showLast: 0, showDays: false, done: false, collapsed: false, position: at.position }
  return change('The list', [{ kind: 'list', id, make: l }], () => call('POST', `/boards/${boardId}/lists`, { id, name }))
}

export const updateList = (id: string, set: Partial<Pick<List, 'name' | 'color' | 'cardLimit' | 'showLast' | 'showDays' | 'done'>>) =>
  change('The list', [{ kind: 'list', id, set }], () => call('PATCH', '/lists/' + id, set))

export function moveList(boardId: string, id: string, index: number) {
  const b = board(boardId)
  if (!b || b.lists.findIndex((l) => l.id === id) === index) return
  const at = spot(b.lists.filter((l) => l.id !== id), index)
  change('Moving the list', [{ kind: 'list', id, set: { position: at.position } }], () => call('POST', `/lists/${id}/move`, at.body))
}

export function archiveList(boardId: string, id: string) {
  if (!canEdit()) return
  const index = board(boardId)?.lists.findIndex((l) => l.id === id) ?? -1
  const kept = cardsOf(boardId, id)
  change('Archiving the list', [{ kind: 'list', id, set: { archivedAt: now() } }], () => call('POST', `/lists/${id}/archive`))
  toast('List archived', 'archived', () => {
    const at = spot(board(boardId)?.lists ?? [], index)
    change('Restoring the list', [{ kind: 'list', id, set: { archivedAt: undefined, position: at.position } }, ...kept.map((c): Edit => ({ kind: 'card', id: c.id, make: c }))], async () => {
      await call('POST', `/lists/${id}/restore`)
      return call('POST', `/lists/${id}/move`, at.body)
    })
  }, id)
}

/* Cards */

/** What a new card gets from the filter. An agent of somebody else can only be chosen by them. */
export function gets(boardId: string): { labels: string[]; assignee: ActorRef | undefined } {
  const { labels, person: who } = given(filter.value), person = who === 'me' ? session.value.person?.id : who, p = board(boardId)?.people.find((p) => p.id === person), a = shownAgents.value?.find((a) => a.id === person)
  return { labels, assignee: p ? refTo(p) : a && agentRef(a) }
}

export function createCard(boardId: string, listId: string, title: string) {
  const id = newId(), at = spot(cardsOf(boardId, listId), -1)
  const { labels, assignee } = gets(boardId)
  if (filter.value.length) staying.value = [...staying.value, id]
  const c: Card = { id, code: '', boardId, listId, title, ...(labels.length && { labels: sorted([...labels]) }), assignee, position: at.position, hasDescription: false, itemsDone: 0, itemsTotal: 0, comments: 0, attachments: 0, createdAt: now(), inListSince: now() }
  return change('The card', [{ kind: 'card', id, make: c }], () => call('POST', `/lists/${listId}/cards`, { id, title, ...(labels.length && { labels }), ...(assignee && { assignee: keyOf(assignee) }) }))
}

/**
 * Moves a card to an index among the cards that a list shows, counted without the card
 * itself. -1 is the end. `unseen` is for a drop on a collapsed list, which then shows how it goes.
 */
export function moveCard(boardId: string, id: string, listId: string, index: number, unseen = false) {
  const seen = board(boardId)?.seen.get(listId) ?? [], here = seen.findIndex((c) => c.id === id)
  if (here === index && index >= 0) return
  const all = cardsOf(boardId, listId, id), there = seen.filter((c) => c.id !== id), next = there[index]
  // While filtered, it goes right after the card above it. What is between that and the next one doesn't show.
  const at = spot(all, showing.peek().length && index >= 0 ? all.indexOf(there[index - 1]!) + 1 : next ? all.indexOf(next) : -1)
  const stays = board(boardId)?.cards.get(listId)?.some((c) => c.id === id)
  change('Moving the card', [{ kind: 'card', id, set: { listId, position: at.position, ...(!stays && { inListSince: now() }) } }], () => call('POST', `/cards/${id}/move`, { listId, ...at.body }), { at: unseen ? listId : 'list:' + id })
}

export function archiveCard(boardId: string, id: string) {
  if (!canEdit()) return
  const b = board(boardId)
  let home: { listId: string; index: number } | null = null
  if (b) for (const [listId, cards] of b.cards) { const index = cards.findIndex((c) => c.id === id); if (index >= 0) home = { listId, index } }
  change('Archiving the card', [{ kind: 'card', id, set: { archivedAt: now() } }], () => call('POST', `/cards/${id}/archive`))
  toast('Card archived', 'archived', () => {
    if (!home || !board(boardId)?.cards.has(home.listId)) { change('Restoring the card', [], () => call('POST', `/cards/${id}/restore`)).then((ok) => { if (ok) toast('The card is back', 'back') }); return }
    const { listId, index } = home, at = spot(cardsOf(boardId, listId), index)
    change('Restoring the card', [{ kind: 'card', id, set: { archivedAt: undefined, listId, position: at.position, inListSince: now() } }], async () => {
      await call('POST', `/cards/${id}/restore`)
      return call('POST', `/cards/${id}/move`, { listId, ...at.body })
    })
  }, id)
}

export const renameCard = (id: string, title: string) => change('The title', [{ kind: 'card', id, set: { title } }], () => call('PATCH', '/cards/' + id, { title }), { at: 'title:' + id })
/** To nobody without `to`. */
export const assignCard = (id: string, to: ActorRef | undefined) => change('The assignee', [{ kind: 'card', id, set: { assignee: to } }], () => call('PATCH', '/cards/' + id, { assignee: to?.agentId ?? to?.personId ?? '' }), { at: 'who:' + id })
/** Without a day, it is no longer due. */
export const dateCard = (id: string, due: string) => change('The due date', [{ kind: 'card', id, set: { due: due || undefined } }], () => call('PATCH', '/cards/' + id, { due }), { at: 'due:' + id })
export const describeCard = (id: string, text: string) =>
  change('The description', [{ kind: 'description', id, set: { text } }, { kind: 'card', id, set: { hasDescription: text !== '' } }], () => call('PATCH', '/cards/' + id, { description: text }))
export const restoreDescription = (id: string, entry: string, text: string) =>
  change('The description', [{ kind: 'description', id, set: { text } }, { kind: 'card', id, set: { hasDescription: text !== '' } }], () => call('POST', `/history/${entry}/restore`))

/** Nothing is left to show how it goes on, so a message does. */
function remove(text: string, what: string, edits: Edit[], path: string) {
  if (!canEdit()) return
  const at = 'gone:' + edits[0]!.id
  change(what, edits, () => call('DELETE', path), { at })
  toast(text, 'deleted', undefined, at)
}

/* Checklists. The numbers on the front of the card change along. */

const items = (cardId: string) => shownCard(cardId).peek()?.checklists.flatMap((k) => k.items) ?? []
const count = (cardId: string, all: Item[]): Edit => ({ kind: 'card', id: cardId, set: { itemsTotal: all.length, itemsDone: all.filter((i) => i.done).length } })

export function createChecklist(cardId: string) {
  const id = newId(), at = spot(shownCard(cardId).peek()?.checklists.map((k) => k.checklist) ?? [], -1), name = 'Checklist'
  change('The checklist', [{ kind: 'checklist', id, make: { id, cardId, name, position: at.position } }], () => call('POST', `/cards/${cardId}/checklists`, { id, name }))
}
export const renameChecklist = (id: string, name: string) => change('The checklist', [{ kind: 'checklist', id, set: { name } }], () => call('PATCH', '/checklists/' + id, { name }))
export const deleteChecklist = (cardId: string, id: string) =>
  remove('Checklist removed', 'Removing the checklist', [{ kind: 'checklist', id, gone: true }, count(cardId, items(cardId).filter((i) => i.checklistId !== id))], '/checklists/' + id)

export function createItem(cardId: string, checklistId: string, text: string) {
  const all = items(cardId), id = newId()
  const i: Item = { id, cardId, checklistId, text, done: false, position: spot(all.filter((x) => x.checklistId === checklistId), -1).position }
  return change('The item', [{ kind: 'item', id, make: i }, count(cardId, [...all, i])], () => call('POST', `/checklists/${checklistId}/items`, { id, text }))
}
export const updateItem = (cardId: string, id: string, set: Partial<Pick<Item, 'text' | 'done'>>) =>
  change('The item', [{ kind: 'item', id, set }, count(cardId, items(cardId).map((i) => i.id === id ? { ...i, ...set } : i))], () => call('PATCH', '/items/' + id, set))
export const deleteItem = (cardId: string, id: string) =>
  remove('Item removed', 'Removing the item', [{ kind: 'item', id, gone: true }, count(cardId, items(cardId).filter((i) => i.id !== id))], '/items/' + id)

/* Comments */

const comments = (cardId: string, by: number): Edit => ({ kind: 'card', id: cardId, set: { comments: (shownCard(cardId).peek()?.comments.length ?? 0) + by } })
export function createComment(cardId: string, text: string) {
  const id = newId(), { id: personId, name, color, picture } = session.peek().person!
  return change('The comment', [{ kind: 'comment', id, make: { id, cardId, text, author: { personId, name, color, picture, automated: false }, createdAt: now() } }, comments(cardId, 1)], () => call('POST', `/cards/${cardId}/comments`, { id, text }))
}
export const updateComment = (id: string, text: string) => change('The comment', [{ kind: 'comment', id, set: { text } }], () => call('PATCH', '/comments/' + id, { text }))
export const deleteComment = (cardId: string, id: string) =>
  remove('Comment deleted', 'Deleting the comment', [{ kind: 'comment', id, gone: true }, comments(cardId, -1)], '/comments/' + id)

/* Links */

/** Without a name, the server finds one. The site stands in for it until then. */
export function createLink(cardId: string, url: string, name: string) {
  const id = newId()
  return change('The link', [{ kind: 'link', id, make: { id, cardId, url, name: name || new URL(url).hostname, createdAt: now() } }], () => call('POST', `/cards/${cardId}/links`, { id, url, name }))
}
export const deleteLink = (id: string) => remove('Link removed', 'Removing the link', [{ kind: 'link', id, gone: true }], '/links/' + id)

/* Attachments */

const files = (cardId: string, by: number): Edit => ({ kind: 'card', id: cardId, set: { attachments: (shownCard(cardId).peek()?.attachments.length ?? 0) + by } })
// Four files are sent at a time. The server lets each person send eight.
const lanes: Promise<unknown>[] = []
let nextLane = 0
/** Those on their way, to stop one. */
const uploads = new Map<string, AbortController>()
export const stopUpload = (id: string) => uploads.get(id)?.abort()
export function attach(cardId: string, file: File, maxMb: number) {
  if (file.size > maxMb * 1048576) { problem.value = `That file is over the ${maxMb} MB limit.`; return }
  const id = newId()
  const a = { id, cardId, name: file.name, size: file.size, type: file.type, hasPreview: false, createdAt: now(), uploading: true } as Attachment
  const body = new FormData(), n = nextLane++ % 4, stop = new AbortController(), { signal } = stop
  uploads.set(id, stop)
  body.set('id', id)
  body.set('file', file, file.name)
  change('The file', [{ kind: 'attachment', id, make: a }, files(cardId, 1)], () => {
    const sent = (lanes[n] ?? Promise.resolve()).then(() => call('POST', `/cards/${cardId}/attachments`, body, false, signal))
      // It looks the same as a lost connection, but trying again doesn't help.
      .catch(async (e) => {
        if (e instanceof Unreachable) await file.slice(-1).arrayBuffer().catch(() => { throw new ApiError(400, 'It was moved or changed. Choose it again.') })
        throw e
      })
    lanes[n] = sent.catch(() => {})
    return sent
  }, { aside: true, stop: signal }).finally(() => uploads.delete(id))
}
export const deleteAttachment = (cardId: string, id: string) =>
  remove('File removed', 'Removing the file', [{ kind: 'attachment', id, gone: true }, files(cardId, -1)], '/attachments/' + id)
