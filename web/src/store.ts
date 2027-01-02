// What the app knows. Two layers: `base` is what the server said, changed only
// by snapshots and live events. On top are the person's own changes that the
// server hasn't confirmed yet. Screens show both, so a change appears at once,
// and disappears by itself when saving it fails.
import { computed, effect, signal, type ReadonlySignal } from '@preact/signals'
import { ApiError, call, get, Unreachable, type Answer, changing } from './api'
import { numberOf } from './codes'
import { folded } from './folds'
import { relabel, relabeled, type Relabel } from './labels'
import { inView, old, own, path, staying, together } from './router'
import { dueOf, fits, given, type Pick, picksOf, same } from './filters'
import type { ActorRef, Agent, Assigned, Attachment, Board, BoardSummary, BoardView, Card, CardView, Checklist, Comment, Event, HistoryEntry, Item, LatestCards, Link, List, Me, Member, Older, PersonRef, Role, Session, Sign, Somebody, View } from './types'

type Row = { id: string }
type Table<T extends Row> = Map<string, T>

export interface BoardBase { seq: number; board: Board; role: Role; people: Member[]; lists: Table<List>; cards: Table<Card>
  /** The cards of a list that aren't here, because they came in before all that are. */
  away: Map<string, Older> }
export interface CardBase {
  seq: number; card: Card; description: string; moreHistory: boolean
  checklists: Table<Checklist>; items: Table<Item>; links: Table<Link>; comments: Table<Comment>; history: Table<HistoryEntry>; attachments: Table<Attachment>
}

/** One part of an unconfirmed change, in the same terms as events. */
export type Edit = { kind: string; id: string } & ({ make: object } | { set: object } | { gone: true })
interface Op { edits: Edit[]; seq: number }

export interface Boot { session: Session; seq: number; boards?: BoardSummary[]; board?: BoardView; card?: CardView; missing?: boolean }

const table = <T extends Row>(rows: T[]): Table<T> => new Map(rows.map((r) => [r.id, r]))

const boards = new Map<string, BoardBase>()
const cards = new Map<string, CardBase>()
let summaries: BoardSummary[] | null = null
let agents: Agent[] | null = null
let people: Somebody[] | null = null
let assigned: Assigned | null = null
let recent: Event[] = [] // replayed over snapshots that are older than the stream
let seen = 0 // last event received
const tick = signal(0)
const ops = signal<Op[]>([])
const changed = () => { tick.value++ }

export const session = signal<Session>({} as Session)
/** Whether the person did something, and not one of their agents or somebody else. */
export const mine = (a: ActorRef) => !a.automated && a.personId === session.value.person?.id
/** Another name, color, or picture shows at once. */
export const setMe = (p: Partial<Me>) => { session.value = { ...session.value, person: { ...session.value.person!, ...p } } }
export const online = signal(true)
export const archiveChanged = signal(0)
/** Another version than the one this page came from, once the server runs that. It has no name when that isn't known. */
export const installed = signal<{ version?: string | undefined } | null>(null)
/** Whether a version has notes to read here. Only a release does, not a beta or what somebody built. */
export const hasNotes = (version = '') => /^[\d.]+$/.test(version)
let running: string | undefined, ours: string | undefined
/** Cards that an agent, a script, or somebody else just changed. The highlight is hot, then it cools down. */
export type Touch = 'hot' | 'cool'
export const touched = signal<ReadonlyMap<string, Touch>>(new Map())
let summariesStale = false

/* Snapshots */

const boardBase = (v: BoardView): BoardBase => ({ seq: v.seq, board: v.board, role: v.role, people: v.people, lists: table(v.lists), cards: table(v.cards), away: new Map(v.older?.map((o) => [o.listId, o])) })
const cardBase = (v: CardView): CardBase => ({
  seq: v.seq, card: v.card, description: v.description, moreHistory: v.history.length >= 50,
  checklists: table(v.checklists), items: table(v.items), links: table(v.links), comments: table(v.comments), history: table(v.history), attachments: table(v.attachments),
})

/* Codes. Everything here goes by ID. A code in an address is looked up once: HOME for a
   board, HOME-42 for a card. Something made here has its ID there until its code comes. */

const refs = new Map<string, string>() // a code from an address, or one a board had before → ID
export const isID = (ref: string) => ref.length > 20
/** Tells the address of a card from that of a board. */
export const isCard = (ref: string) => isID(ref) ? boardOf(ref) !== undefined : ref.includes('-')
const know = (ref: string | undefined, id: string) => { if (ref && !isID(ref)) refs.set(ref.toUpperCase(), id) }

/** The ID of the board in an address, when that is known yet. */
export function boardID(ref: string): string | undefined {
  tick.value
  if (isID(ref)) return boards.has(ref) ? ref : undefined
  const code = ref.toUpperCase()
  for (const [id, b] of boards) if (b.board.code === code) return id
  return summaries?.find((b) => b.code === code)?.id ?? refs.get(code)
}
/** The ID of the card in an address, when that is known yet. */
export function cardID(ref: string): string | undefined {
  tick.value
  if (!isCard(ref) || isID(ref)) return isCard(ref) ? ref : undefined
  const code = ref.toUpperCase(), at = code.lastIndexOf('-'), n = code.slice(at + 1)
  const board = boardID(code.slice(0, at))
  for (const c of boards.get(board ?? '')?.cards.values() ?? []) if (c.code && numberOf(c.code) === n) return c.id
  for (const [id, c] of cards) if (c.card.boardId === board && numberOf(c.card.code) === n) return id
  return refs.get(code)
}
export const boardPath = (id: string) => '/b/' + (boards.get(id)?.board.code || summaries?.find((b) => b.id === id)?.code || id)
/** The code of a card, when that is known yet. */
export const codeOf = (id: string) => cards.get(id)?.card.code || boards.get(boardOf(id) ?? '')?.cards.get(id)?.code
/** The address of a view has its ID until the server has made one of its name. */
export const viewPath = (id: string, v: View) => boardPath(id) + '/' + encodeURIComponent(v.slug || v.id)
export const openPath = (id: string) => openView.value ? viewPath(id, openView.value) : boardPath(id)
export const cardPath = (id: string) => '/b/' + (codeOf(id) || id)

/** A new code for a board is also a new one for its cards. */
const recoded = (c: Card, b: Board): Card => !c.code || c.code === b.code + '-' + numberOf(c.code) ? c : { ...c, code: b.code + '-' + numberOf(c.code) }

function keepBoard(v: BoardView) {
  const b = boardBase(v)
  boards.set(v.board.id, b)
  for (const e of recent) toBoard(b, e)
  changed()
}

function keepCard(v: CardView) {
  const c = cardBase(v)
  cards.set(v.card.id, c)
  for (const e of recent) toCard(c, e)
  changed()
}

export function start(boot: Boot) {
  session.value = boot.session
  running = ours = boot.session.version
  seen = boot.seq
  summaries = boot.boards ?? null
  if (boot.board) keepBoard(boot.board)
  if (boot.card) keepCard(boot.card)
  const [, kind, ref] = path.value.split('/')
  if (kind === 'b') know(ref, (boot.card?.card ?? boot.board?.board)?.id ?? '')
  if (boot.session.state === 'open') connect()
}

const loading = new Map<string, Promise<void>>()
function once(key: string, load: () => Promise<void>): Promise<void> {
  let p = loading.get(key)
  if (!p) loading.set(key, p = load().finally(() => loading.delete(key)))
  return p
}

/** With `all`, also the older cards that its lists hide. */
export const loadBoard = (id: string, again = false, all = false) => boards.has(id) && !again ? Promise.resolve() : once('b' + id + all, async () => { const v = await get<BoardView>(`/boards/${id}${all ? '' : '?recent=true'}`); know(id, v.board.id); keepBoard(v) })
/** The next cards of a list that aren't here yet. */
export const loadOlder = (id: string, list: string) => once('o' + list, async () => {
  const from = boards.get(id)?.away.get(list)
  if (!from) return
  const v = await get<LatestCards>(`/lists/${list}/cards?from=${from.from}`)
  const b = boards.get(id), o = b?.away.get(list)
  if (o?.from !== from.from) return // the board was loaded again meanwhile
  let left = o.count
  for (const c of v.cards) {
    if (b!.cards.has(c.id)) continue
    // What happened since the answer was made.
    const last = recent.filter((e) => e.seq > v.seq).flatMap((e) => e.changes).filter((x) => x.kind === 'card' && x.id === c.id).pop()
    const now = last ? last.value as Card | undefined : c
    if (!now || now.archivedAt) continue
    b!.cards.set(c.id, now)
    left--
  }
  v.older ? b!.away.set(list, { ...v.older, count: Math.max(1, left) }) : b!.away.delete(list)
  changed()
}).catch(() => { problem.value = 'The older cards couldn’t be loaded. Try again.' })
export const loadCard = (id: string, again = false) => cards.has(id) && !again ? Promise.resolve() : once('c' + id, async () => {
  // A card made a moment ago may still be on its way to the server.
  if (ops.value.some((o) => o.edits.some((e) => e.id === id && 'make' in e))) await queue
  const v = await get<CardView>('/cards/' + id)
  know(id, v.card.id)
  keepCard(v)
})
export const loadBoards = () => summaries && !summariesStale ? Promise.resolve() : once('all', async () => {
  summariesStale = false
  try { summaries = await get<BoardSummary[]>('/boards') } catch (e) { summariesStale = true; throw e }
  changed()
})
/** The cards the person has, on all boards. The bar shows how many, so this is always kept fresh. */
export const loadMine = () => once('mine', async () => { assigned = await get<Assigned>('/cards/assigned'); for (const e of recent) if (e.seq > assigned.seq) toMine(e); changed() })
/** Loads something, and again once the server is back when it couldn't be reached. Returns false when it isn't there. */
export async function until(load: () => Promise<unknown>): Promise<boolean> {
  for (;;) try { await load(); return true } catch (e) {
    if (e instanceof ApiError && e.status < 500 && e.status !== 429) return false
    await reconnected()
  }
}
export const loadAgents = () => once('agents', async () => { agents = await get<Agent[]>('/agents'); changed() })
export const loadPeople = () => once('people', async () => { people = await get<Somebody[]>('/people'); changed() })
export async function loadHistory(id: string) {
  const c = cards.get(id)
  if (!c) return
  const oldest = [...c.history.keys()].sort()[0]
  const more = await get<HistoryEntry[]>(`/cards/${id}/history?before=${oldest}`)
  for (const h of more) c.history.set(h.id, h)
  c.moreHistory = more.length >= 50
  changed()
}
/** Loads a card a little early, when it looks like it will be opened. */
export const expectCard = (id: string) => { if (online.value) loadCard(id).catch(() => {}) }
/** The board a card is on, when that is known yet. */
export function boardOf(card: string): string | undefined {
  tick.value
  const known = cards.get(card)?.card.boardId
  if (known) return known
  for (const [id, b] of boards) if (b.cards.has(card)) return id
  // Just made, and not saved yet.
  for (const o of ops.value) for (const e of o.edits) if (e.kind === 'card' && e.id === card && 'make' in e) return (e.make as Card).boardId
  return undefined
}

/* Events */

function put<T extends Row>(t: Table<T>, id: string, value: unknown) { value === undefined ? t.delete(id) : t.set(id, value as T) }

/** One card less, or all of them, among those that aren't here. */
function away(b: BoardBase, list: string, all = false) {
  const o = b.away.get(list)
  if (o) all || o.count < 2 ? b.away.delete(list) : b.away.set(list, { ...o, count: o.count - 1 })
}
/** Whether a card that isn't here is now. One that is older than what the list shows stays away. */
function arrives(b: BoardBase, e: Event, c?: Card): boolean {
  if (e.type === 'card.moved' && e.from) away(b, e.from.id)
  else if (e.type === 'card.archived') away(b, c!.listId)
  else return /^(card\.(created|restored)|list\.restored)$/.test(e.type) || !!c && !c.archivedAt && !b.away.has(c.listId)
  return true
}

function toBoard(b: BoardBase, e: Event) {
  if (e.seq <= b.seq) return
  b.seq = e.seq
  for (const c of e.changes) {
    if (c.kind === 'board' && c.id === b.board.id && c.value) {
      know(b.board.code, c.id)
      b.board = c.value as Board
      for (const [id, x] of b.cards) b.cards.set(id, recoded(x, b.board))
    }
    if (c.kind === 'label') {
      for (const [id, x] of b.cards) b.cards.set(id, relabeled(x, c.value as Relabel))
      if (b.board.id === here.peek().board) refilter(c.value as Relabel)
    }
    if (c.kind === 'list') {
      const was = b.lists.get(c.id), l = c.value as List | undefined
      put(b.lists, c.id, l)
      if (e.type === 'list.restored') away(b, c.id, true) // they all come with it
      // Other cards show now, and only the server has them.
      else if (was && l && b.away.has(c.id) && (was.showLast !== l.showLast || was.showDays !== l.showDays)) setTimeout(() => loadBoard(b.board.id, true).catch(() => {}))
    }
    if (c.kind === 'member') {
      const m = c.value as Member | undefined
      b.people = m && b.people.some((p) => p.id === c.id) ? b.people.map((p) => p.id === c.id ? m : p) : [...b.people.filter((p) => p.id !== c.id), ...(m ? [m] : [])]
      if (m && c.id === session.value.person?.id) b.role = m.role
    }
    if (c.kind === 'card' && (b.cards.has(c.id) || arrives(b, e, c.value as Card | undefined))) put(b.cards, c.id, c.value)
  }
}

const parts = { checklist: 'checklists', item: 'items', link: 'links', comment: 'comments', history: 'history', attachment: 'attachments' } as const
function toCard(d: CardBase, e: Event) {
  if (e.seq <= d.seq) return
  d.seq = e.seq
  for (const c of e.changes) {
    if (c.kind === 'card' && c.id === d.card.id && c.value) { know(d.card.code, c.id); d.card = c.value as Card }
    if (c.kind === 'board' && c.id === d.card.boardId && c.value) d.card = recoded(d.card, c.value as Board)
    if (c.kind === 'label' && c.id === d.card.boardId) d.card = relabeled(d.card, c.value as Relabel)
    if (c.kind === 'description' && c.id === d.card.id) d.description = (c.value as { text: string }).text
    const part = parts[c.kind as keyof typeof parts]
    // An event can be about several cards.
    if (part && ((c.value as { cardId: string } | undefined)?.cardId ?? d.card.id) === d.card.id) put(d[part] as Table<Row>, c.id, c.value)
  }
}

/** The page listens here, to show a move. It is told while the card is still where it was. */
export const aboutToMove = {
  tell: (_card: string, _list: string) => {},
  /** The list a card is in now. */
  listOf: (id: string) => { const b = boardOf(id), all = b && shownBoard(b).peek()?.cards; if (all) for (const [list, c] of all) if (c.some((x) => x.id === id)) return list; return undefined },
}
/** The person's own moves, and taking them back when saving fails. */
function tellMoves(edits: Edit[]) {
  for (const e of edits) if (e.kind === 'card' && 'set' in e && 'position' in e.set) { const list = aboutToMove.listOf(e.id); if (list) aboutToMove.tell(e.id, list) }
}

/** What nobody has waits for everyone on its board once it has a date. */
const waits = (c: Card) => c.assignee ? mine(c.assignee) : !!c.due
let mineTimer: ReturnType<typeof setTimeout>
/** What changed on a card that is there shows at once. For all else, such as the last comment, the server is asked. */
function toMine(e: Event) {
  const all = assigned!, had = (id: string | undefined) => all.cards.some((c) => c.id === id)
  let stale = had(e.cardId) || /^(board|list)\./.test(e.type) || e.type === 'card.assigned'
  for (const c of e.changes) {
    if (/^(person|agent)$/.test(c.kind)) stale = true
    if (c.kind !== 'card') continue
    const now = c.value as Card | undefined
    stale ||= had(c.id) || !!now && waits(now)
    // What it no longer has isn't in there.
    all.cards = all.cards.flatMap((x) => x.id !== c.id || !now && x.boardId !== e.boardId ? x : now ? { ...x, assignee: undefined, due: undefined, labels: undefined, ...now } : [])
  }
  if (stale) { clearTimeout(mineTimer); mineTimer = setTimeout(until, 200, loadMine) }
}

function apply(e: Event) {
  if (e.seq <= seen) return
  if (e.type === 'card.moved' && e.cardId) { const list = aboutToMove.listOf(e.cardId); if (list) aboutToMove.tell(e.cardId, list) }
  seen = e.seq
  recent.push(e)
  if (recent.length > 2000) recent = recent.slice(-1000)
  if (e.boardId) {
    const b = boards.get(e.boardId)
    if (b) toBoard(b, e)
    if (!e.cardId) for (const c of cards.values()) if (c.card.boardId === e.boardId) toCard(c, e)
    // The overview is loaded again a moment later, and would show the board as it was until then.
    for (const c of e.changes) if (c.kind === 'board' && c.value) summaries = summaries?.map((s) => s.id === c.id ? { ...s, archivedAt: undefined, ...c.value as Board } : s) ?? null
    // How many cards a view has is only known here when all of them are.
    if (!b || e.type.startsWith('board.') || b.board.views?.length && b.away.size) staleSummaries()
    // Deleted, or not shared with the person any more.
    if (/^board\.(deleted|removed)$/.test(e.type)) {
      boards.delete(e.boardId)
      for (const [id, c] of cards) if (c.card.boardId === e.boardId) cards.delete(id)
      summaries = summaries?.filter((b) => b.id !== e.boardId) ?? null
      staleSummaries()
    }
  }
  // The person put their boards in another order, maybe on another device.
  for (const c of e.changes) if (c.kind === 'place') summaries = summaries?.map((s) => s.id === c.id ? { ...s, ...c.value as object } : s) ?? null
  if (e.cardId) {
    const c = cards.get(e.cardId)
    if (c) toCard(c, e)
    // It is gone for whoever isn't on the board it went to. The others know by now where it is.
    if (c?.card.boardId === e.boardId && e.changes.some((x) => x.id === e.cardId && !x.value)) cards.delete(e.cardId)
    // The comment takes the place of the sign in one go.
    if (e.type === 'comment.created') signs.value = signs.value.filter((s) => s.cardId !== e.cardId || s.on === 'card' || s.on === 'description' || (s.who.agentId ?? s.who.personId) !== (e.actor.agentId ?? e.actor.personId))
    if (!mine(e.actor)) touch(e.cardId)
  }
  // Comments show the icon the agent has now, and assigned cards also its name.
  for (const c of e.changes) if (c.kind === 'agent' && c.value) {
    const { name, icon } = c.value as Agent
    for (const d of cards.values()) for (const [id, m] of d.comments) if (m.author.agentId === c.id) d.comments.set(id, { ...m, author: { ...m.author, icon } })
    reassign((a) => a.agentId === c.id ? { ...a, name, icon } : a)
  }
  if (agents) for (const c of e.changes) if (c.kind === 'agent') {
    agents = agents.filter((a) => a.id !== c.id)
    if (c.value) agents = [...agents, c.value as Agent].sort((a, b) => a.createdAt < b.createdAt ? -1 : 1)
  }
  for (const c of e.changes) if (c.kind === 'person') {
    if (c.value) renamed(c.value as PersonRef)
    if (people) loadPeople().catch(() => {})
  }
  for (const c of e.changes) if (c.kind === 'update') session.value = { ...session.value, update: c.value as Session['update'] }
  if (e.changes.some((c) => c.kind === 'asking')) get<Session>('/session').then(({ asks }) => { session.value = { ...session.value, asks } }, () => {})
  if (/\.(archived|restored|deleted)$/.test(e.type)) archiveChanged.value++
  if (ops.value.some((o) => o.seq && o.seq <= seen)) ops.value = ops.value.filter((o) => !o.seq || o.seq > seen)
  if (assigned) toMine(e)
  changed()
  listener.event(e)
}

/** Somebody who has cards goes by another name or face. */
function reassign(now: (a: ActorRef) => ActorRef) {
  const to = (c: Card): Card => { const a = c.assignee && now(c.assignee); return a === c.assignee ? c : { ...c, assignee: a } }
  for (const b of boards.values()) for (const [id, c] of b.cards) b.cards.set(id, to(c))
  for (const d of cards.values()) d.card = to(d.card)
}
/** What somebody wrote, and where they are shown, has the name, color, and picture they have now. */
function renamed(p: PersonRef) {
  const now = <T extends PersonRef>(m: T): T => m.id === p.id ? { ...m, picture: undefined, ...p } : m
  const ref = (a: ActorRef): ActorRef => a.personId !== p.id ? a : a.automated ? { ...a, for: p.name } : { ...a, name: p.name, color: p.color, picture: p.picture }
  for (const b of boards.values()) b.people = b.people.map(now)
  summaries = summaries?.map((s) => ({ ...s, people: s.people.map(now) })) ?? null
  for (const d of cards.values()) for (const [id, m] of d.comments) if (m.author.personId === p.id) d.comments.set(id, { ...m, author: ref(m.author) })
  reassign(ref)
  if (session.value.person?.id === p.id) setMe({ picture: undefined, ...p })
}

let staleTimer = 0
function staleSummaries() {
  summariesStale = true
  if (watching && !staleTimer) staleTimer = window.setTimeout(() => { staleTimer = 0; until(loadBoards) }, 200)
}
/** How many parts of the screen show the boards, such as the page and the menu on the bird. */
let watching = 0
/** Keeps the overview fresh while it is on screen. */
export function watchBoards() {
  watching++
  until(loadBoards)
  return () => { watching-- }
}

const touches = new Map<string, ReturnType<typeof setTimeout>>()
function touch(id: string) {
  const show = (t: Touch | null) => { const m = new Map(touched.value); t ? m.set(id, t) : m.delete(id); touched.value = m }
  clearTimeout(touches.get(id))
  // The same card again keeps its highlight, without starting over.
  if (touched.value.get(id) !== 'hot') show('hot')
  touches.set(id, setTimeout(() => {
    show('cool')
    touches.set(id, setTimeout(() => { touches.delete(id); show(null) }, 400))
  }, 2600))
}

/** Events were missed for good, so load what is open again. */
async function reset(seq: number) {
  recent = []
  seen = seq
  const [b, c] = [[...boards.keys()], [...cards.keys()]]
  summariesStale = true
  const again = (load: Promise<void>, drop: () => void) => load.catch((e) => { if (e instanceof ApiError && e.status === 404) { drop(); changed() } })
  await Promise.allSettled([...b.map((id) => again(loadBoard(id, true), () => boards.delete(id))), ...c.map((id) => again(loadCard(id, true), () => cards.delete(id))), loadBoards(), ...(assigned ? [loadMine()] : []), ...(agents ? [loadAgents()] : []), ...(people ? [loadPeople()] : [])])
  ops.value = ops.value.filter((o) => !o.seq || o.seq > seq)
  listener.missed()
}

/* Who is busy on a card right now. Only the stream knows, and nothing keeps it. */

export const signs = signal<Sign[]>([])
const whose = (s: Sign) => s.cardId + (s.who.agentId ?? s.who.personId)
// Working on the whole card is next to what they do there right now.
const signed = (s: Sign) => { signs.value = [...signs.value.filter((x) => whose(x) !== whose(s) || (x.on === 'card') !== (s.on === 'card')), ...(s.on && !s.ended ? [s] : [])] }
/** The cards that agents work on, each with the agent. It is one text, so that cards only hear of it when that changes. */
const jobs = computed(() => signs.value.filter((s) => s.on === 'card').map(whose).join())
/** Whether whoever has a card works on it right now. */
export const working = (id: string, a: ActorRef) => a.automated && jobs.value.includes(id + a.agentId)
let shown = { card: '', on: '', at: 0 }
/** Shows the others that the person is writing. It is said again every ten seconds, for as long as they go on. */
export function writing(card: string, on: 'comment' | 'description') {
  if (shown.card === card && shown.on === on && Date.now() - shown.at < 10_000) return
  // There may be nobody to see it.
  if (boards.get(boardOf(card) ?? '')?.people.length === 1 && agents && !agents.length) return
  shown = { card, on, at: Date.now() }
  call('POST', `/cards/${card}/working`, { on }).catch(() => {})
}
/** They stopped, or sent it. Once that is saved, the server knows by itself. */
export function wrote(card: string, on: 'comment' | 'description', sent = false) {
  if (shown.card !== card || shown.on !== on) return
  if (!sent) call('DELETE', `/cards/${card}/working`).catch(() => {})
  shown = { card: '', on: '', at: 0 }
}

let source: EventSource | null = null
let retry = 0, tries = 0, quiet = 0, hidden = 0, dropped = 0
let waiting: (() => void)[] = []
let heardAt = 0, connecting = false
let arrivals: ((seq: number) => void)[] = []

/** The number of the last event so far, once the stream is known to work. What was missed still has to arrive. */
export const latest = () => new Promise<number>((go) => {
  if (source && !connecting && Date.now() - heardAt < 20_000) return go(seen)
  arrivals.push(go)
  if (!connecting) { tries = 0; connect() }
})
/** Hears every event, and that some were missed for good. */
export const listener = { event: (_e: Event) => {}, missed: () => {} }

function alive() {
  clearTimeout(quiet); clearTimeout(dropped); dropped = 0
  // The server says something every 15 seconds. Longer silence means it's gone.
  quiet = window.setTimeout(lost, 35_000)
  tries = 0
  heardAt = Date.now()
  if (!online.value) online.value = true
  for (const go of waiting.splice(0)) go()
}

function connect() {
  clearTimeout(retry)
  source?.close()
  connecting = true
  source = new EventSource('/api/v1/events?after=' + seen)
  source.addEventListener('ping', (m) => {
    alive()
    const { seq, version } = JSON.parse(m.data)
    if (seq === undefined) return
    runs(version)
    signs.value = [] // those there are come next
    connecting = false
    for (const go of arrivals.splice(0)) go(seq)
  })
  source.addEventListener('change', (m) => { alive(); apply(JSON.parse(m.data)) })
  source.addEventListener('working', (m) => { alive(); signed(JSON.parse(m.data)) })
  source.addEventListener('reset', (m) => { alive(); reset(JSON.parse(m.data).seq) })
  source.onerror = lost
}

/** The server says its version whenever the stream starts, so also after every restart. */
function runs(version: string | undefined) {
  if (version === running) return // it may have been told and closed
  running = version
  installed.value = version === ours ? null : { version }
  // The version that was out may be the one that runs now.
  session.value = { ...session.value, update: undefined }
}

function lost() {
  source?.close(); source = null; connecting = false
  clearTimeout(quiet); clearTimeout(retry)
  // A restart of the server is over before anyone needs to know about it.
  if (!dropped) dropped = window.setTimeout(() => { online.value = false }, 1500)
  retry = window.setTimeout(again, Math.min(10_000, 250 * 2 ** tries++))
}

async function again() {
  try {
    const { ended } = changing, s = await get<Session>('/session')
    // Somebody else can be picked in another tab. A new password ends the stream before its
    // answer signs this browser back in, and a reload then would lose what comes next.
    if (s.state !== 'open' || s.person?.id !== session.value.person?.id) {
      if (changing.now || changing.ended !== ended) return lost()
      location.reload()
      return new Promise<void>(() => {}) // nothing is saved for somebody else meanwhile
    }
    connect()
  } catch { lost() }
}
/** After this tab let go of the stream. What is changed right now waits until it is known who is here. */
function wake() {
  if (source || session.value.state !== 'open') return
  clearTimeout(retry)
  tries = 0
  const checked = again()
  queue = queue.then(() => checked)
}

/** Waits for the live stream to be back. */
const reconnected = () => new Promise<void>((go) => { waiting.push(go); if (source === null && !retry) lost() })

if (typeof document !== 'undefined') {
  document.addEventListener('visibilitychange', () => {
    clearTimeout(hidden)
    // Browsers allow few connections, so tabs nobody looks at give theirs back.
    if (document.hidden) hidden = window.setTimeout(() => { source?.close(); source = null; connecting = false; clearTimeout(quiet); clearTimeout(retry); clearTimeout(dropped); dropped = 0 }, 60_000)
    else wake()
  })
  // The browser asks in its own words, and only when the page was used.
  addEventListener('beforeunload', (e) => { if (unsaved()) e.preventDefault() })
  window.addEventListener('online', wake)
}

/* Changes by the person */

export const problem = signal<string | null>(null)

/**
 * What is being saved, or just was, by the ID of the thing or by a name for a
 * place on the screen. <State> shows it there.
 */
export const states = signal<ReadonlyMap<string, 'saving' | 'saved'>>(new Map())
const busy = new Map<string, number>(), fading = new Map<string, ReturnType<typeof setTimeout>>()
function show(keys: string[], state: 'saving' | 'saved' | null) {
  const m = new Map(states.value)
  for (const k of keys) state ? m.set(k, state) : m.delete(k)
  states.value = m
}
export function track(keys: string[], work: Promise<boolean>) {
  if (!keys.length) return
  for (const k of keys) { busy.set(k, (busy.get(k) ?? 0) + 1); clearTimeout(fading.get(k)) }
  show(keys, 'saving')
  work.then((ok) => {
    const last = keys.filter((k) => { const n = busy.get(k)! - 1; n ? busy.set(k, n) : busy.delete(k); return !n })
    show(last, ok ? 'saved' : null)
    if (ok) for (const k of last) fading.set(k, setTimeout(() => { fading.delete(k); show([k], null) }, 1400))
  })
}
let queue: Promise<unknown> = Promise.resolve()

export function canEdit(): boolean {
  if (!online.value) problem.value = 'You’re offline, so editing is paused.'
  return online.value
}

/**
 * Shows edits at once and saves them. Changes are sent one after the other, so
 * they arrive in the order they were made, except slow ones sent `aside`.
 * `at` is one more place that shows how it goes. `stop` takes the edits back while
 * they are being saved. Returns whether saving worked.
 */
export function change(what: string, edits: Edit[], send: () => Promise<Answer<unknown>>, { aside, at, stop }: { aside?: boolean; at?: string; stop?: AbortSignal } = {}): Promise<boolean> {
  if (!canEdit()) return Promise.resolve(false)
  tellMoves(edits)
  const op: Op = { edits, seq: 0 }
  ops.value = [...ops.value, op]
  const drop = () => { tellMoves(edits); ops.value = ops.value.filter((o) => o !== op) }
  const stopped = new Promise<false>((go) => stop?.addEventListener('abort', () => { drop(); go(false) }))
  const work = queue.then(async () => {
    for (let again = false; ; again = true) {
      try {
        const { seq } = await send()
        if (seq > seen) op.seq = seq // stays until the stream has it
        else drop()
        return true
      } catch (e) {
        if (stop?.aborted) return false
        if (e instanceof Unreachable) { await reconnected(); continue }
        // Sent twice because the first answer got lost, and the first one worked.
        const did = again && e instanceof ApiError && (e.status === 409 && edits.some((x) => 'make' in x) || e.status === 404 && edits.some((x) => 'gone' in x))
        drop()
        if (did) return true
        problem.value = e instanceof ApiError && e.status < 500 ? `${what} wasn’t saved. ${e.message}` : `${what} wasn’t saved. Try again.`
        return false
      }
    }
  })
  if (!aside) queue = work
  const saved = stop ? Promise.race([work, stopped]) : work
  // The first edit is what the person changed. The others only follow from it.
  const e = edits[0]
  track([...(e && !('gone' in e) ? [e.kind === 'description' ? 'description:' + e.id : e.id] : []), ...(at ? [at] : [])], saved)
  return saved
}

/** For calls without anything to show first. `at` is the place that shows how it goes. */
export async function run<T>(method: string, path: string, body?: unknown, at?: string): Promise<T | undefined> {
  if (!canEdit()) return
  const work = send<T>(method, path, body)
  if (at) track([at], work.then((r) => r !== undefined))
  return work
}
export async function send<T>(method: string, path: string, body?: unknown): Promise<T | undefined> {
  try { return (await call<T>(method, path, body)).data ?? ({} as T) } catch (e) { problem.value = e instanceof ApiError ? e.message : 'The server can’t be reached. Try again.' }
}

/** Whether something still has to reach the server. */
const unsaved = () => busy.size > 0 || ops.value.some((o) => !o.seq)
/** Waits until everything is saved and the server is there, so that the page can be loaded again without the browser asking. */
export const settled = () => new Promise<void>((go) => {
  const stop = effect(() => { if (online.value && ops.value.every((o) => o.seq)) { setTimeout(go); queueMicrotask(() => stop()) } })
})

/* What screens show */

function layer<T extends Row>(t: Table<T>, kind: string, pending: Op[], fits: (v: T) => boolean): Table<T> {
  let out = t
  for (const o of pending) for (const e of o.edits) {
    if (e.kind !== kind) continue
    if (out === t) out = new Map(t)
    if ('gone' in e) out.delete(e.id)
    else if ('make' in e) { if (!out.has(e.id) && fits(e.make as T)) out.set(e.id, e.make as T) }
    else { const was = out.get(e.id); if (was) out.set(e.id, { ...was, ...e.set }) }
  }
  return out
}

export const byPosition = (a: { position: string; id: string }, b: { position: string; id: string }) =>
  a.position < b.position ? -1 : a.position > b.position ? 1 : a.id < b.id ? -1 : 1

export interface ShownBoard { board: Board; role: Role; people: Member[]; lists: List[]; cards: Map<string, Card[]>
  /** The cards that lists show. The others are older, or don't fit the filter, which finds older ones too. */
  seen: Map<string, Card[]>
  /** How many cards each list has, how many of them are older, also while they show, how many of those aren't here, and the recent ones. */
  counts: Map<string, { all: number; older: number; away: number; last: Card[] }> }
export interface ShownCard {
  card: Card; description: string; checklists: { checklist: Checklist; items: Item[] }[]
  links: Link[]; comments: Comment[]; history: HistoryEntry[]; attachments: Attachment[]; moreHistory: boolean
}

function cached<T>(make: (id: string) => T | null): (id: string) => ReadonlySignal<T | null> {
  const all = new Map<string, ReadonlySignal<T | null>>()
  return (id) => {
    let s = all.get(id)
    if (!s) all.set(id, s = computed(() => { tick.value; return make(id) }))
    return s
  }
}

function one<T extends Row>(row: T, kind: string, pending: Op[]): T {
  return layer(new Map([[row.id, row]]), kind, pending, () => false).get(row.id) ?? row
}

/** Lists whose older cards are shown too, until the page is loaded again. */
export const opened = signal<readonly string[]>([])
/** The last cards that came into a list, when it shows only those. The server has the same rule in server/src/boards.zig, and sends no others. */
export function lastCards(l: List, cards: Card[]): Card[] {
  if (!l.showLast) return cards
  const since = (c: Card) => Date.parse(c.inListSince)
  if (l.showDays) return cards.filter((c) => since(c) > Date.now() - l.showLast * 864e5)
  const last = new Set([...cards].sort((a, b) => since(b) - since(a) || (a.id < b.id ? 1 : -1)).slice(0, l.showLast))
  return cards.filter((c) => last.has(c))
}

export const shownBoard = cached((id): ShownBoard | null => {
  const b = boards.get(id), pending = ops.value
  if (!b) return null
  const lists = [...layer(b.lists, 'list', pending, (l) => l.boardId === id).values()].filter((l) => !l.archivedAt).map(folded).sort(byPosition)
  const by = new Map<string, Card[]>(lists.map((l) => [l.id, []]))
  for (const c of layer(b.cards, 'card', pending, (c) => c.boardId === id).values()) if (!c.archivedAt) by.get(c.listId)?.push(c)
  const seen = new Map<string, Card[]>(), counts: ShownBoard['counts'] = new Map(), board = one(b.board, 'board', pending)
  const at = showing.value.length ? here.value : {}, all = at.board === id && showing.value
  for (const l of lists) {
    const cards = by.get(l.id)!.sort(byPosition), last = lastCards(l, cards), away = b.away.get(l.id)?.count ?? 0
    counts.set(l.id, { all: cards.length + away, older: cards.length + away - last.length, away, last })
    // The open card stays until it is closed.
    seen.set(l.id, all ? cards.filter((c) => c.id === at.card || staying.value.includes(c.id) || fits(all, c, dueOf(c, l.done, board.dueSoon), session.value.person?.id)) : opened.value.includes(l.id) ? cards : last)
  }
  return { board, role: b.role, people: b.people, lists, cards: by, seen, counts }
})

export const shownCard = cached((id): ShownCard | null => {
  const d = cards.get(id), pending = ops.value
  if (!d) return null
  const mine = (v: { cardId: string }) => v.cardId === id
  const items = [...layer(d.items, 'item', pending, mine).values()].sort(byPosition)
  let description = d.description
  for (const o of pending) for (const e of o.edits) if (e.kind === 'description' && e.id === id && 'set' in e) description = (e.set as { text: string }).text
  return {
    card: one(d.card, 'card', pending), description, moreHistory: d.moreHistory,
    checklists: [...layer(d.checklists, 'checklist', pending, mine).values()].sort(byPosition).map((checklist) => ({ checklist, items: items.filter((i) => i.checklistId === checklist.id) })),
    links: [...layer(d.links, 'link', pending, mine).values()].sort((a, b) => a.createdAt < b.createdAt ? 1 : -1),
    comments: [...layer(d.comments, 'comment', pending, mine).values()].sort((a, b) => a.createdAt < b.createdAt ? -1 : 1),
    history: [...d.history.values()].sort((a, b) => a.id < b.id ? 1 : -1),
    attachments: [...layer(d.attachments, 'attachment', pending, mine).values()].sort((a, b) => a.createdAt < b.createdAt ? -1 : 1),
  }
})

export const shownBoards = computed((): BoardSummary[] | null => {
  tick.value
  if (!summaries) return null
  return [...layer(table(summaries), 'board', ops.value, () => true).values()].filter((b) => !b.archivedAt)
    // One that the person never placed comes after the others.
    .sort((a, b) => (a.place ?? Infinity) - (b.place ?? Infinity) || (a.createdAt < b.createdAt ? -1 : 1))
    .map((s) => {
      // An open board is more recent than its line in the overview.
      const open = shownBoard(s.id).value
      return open ? { ...open.board, place: s.place, role: open.role, people: open.people, cardsPerList: open.lists.map((l) => open.counts.get(l.id)!.all) } : s
    })
})

/** What waits for the person. A change they just made shows at once. */
export const shownMine = computed((): Assigned | null => {
  tick.value
  return assigned && { ...assigned, cards: [...layer(table(assigned.cards), 'card', ops.value, () => false).values()].filter((c) => !c.archivedAt && waits(c)) }
})
export const shownAgents = computed(() => { tick.value; return agents })
export const shownPeople = computed(() => { tick.value; return people })

/** The board in an address, when that is known yet, and the card on it. */
const leads = (to: string): { ref?: string; card?: string | undefined; board?: string | undefined } => {
  const [, kind, ref] = to.split('/')
  if (kind !== 'b' || !ref) return {}
  const card = cardID(ref)
  return { ref, card, board: card ? boardOf(card) : boardID(ref) }
}
export const here = computed(() => leads(path.value))
together.ask = (a, b) => { const x = leads(a), y = leads(b); return !x.board || x.board !== y.board ? 0 : x.card || y.card ? 2 : 1 }

/** The board in the address, without its cards. */
export const openBoard = computed(() => { tick.value; const b = boards.get(here.value.board ?? ''); return b && one(b.board, 'board', ops.value) })
/** The view of it that is open. */
export const openView = computed(() => { const ref = inView.value; return ref ? openBoard.value?.views.find((v) => v.id === ref || v.slug === ref.toLowerCase()) : undefined })
const none: Pick[] = []
/** What the board is filtered by. When somebody saves the view that is open, this follows, unless it was changed here. */
export const filter = computed(() => own.value ?? (openView.value ? picksOf(openView.value) : none))
/** The same, a moment later: what doesn't fit fades out first. Lists go by this one. */
export const showing = computed(() => old.value ?? filter.value)
/** Labels that every card of the open view has, so its cards don't show them. A plain filter hides none. */
export const shared = computed(() => openView.value ? given(showing.value).labels : none)
/** The same, when that isn't just the view that is open. */
export const changes = computed(() => own.value && !(openView.value && same(own.value, picksOf(openView.value))) ? own.value : undefined)
/** A label that it filters by has another name. */
export const refilter = (to: Relabel) => { own.value = own.peek()?.map((p) => p.startsWith('label=') ? 'label=' + relabel(p.slice(6), to) : p) }
/** What the person can do on that board. */
export const role = computed(() => shownBoard(here.value.board ?? '').value?.role ?? 'admin')

/** Puts a new board on screen before the server knows about it. */
export function imagine(v: BoardView) {
  boards.set(v.board.id, boardBase(v))
  changed()
  return () => { boards.delete(v.board.id); changed() }
}

/** For tests. */
export const internals = { signed, apply, keepBoard, keepCard, reset: () => { boards.clear(); cards.clear(); refs.clear(); summaries = null; agents = null; people = null; assigned = null; recent = []; seen = 0; ops.value = []; queue = Promise.resolve(); online.value = true; problem.value = null } }
