// What agents, scripts, and other people did on a board while nobody was looking at it.
// Someone is away when the window isn't in front, or after five minutes of
// nothing.
//
// The server keeps what was seen, for all devices together. The device that
// has the board in front says so for what happens there. The others wait a
// moment before they tell something, so that this can come first.
import { computed, signal } from '@preact/signals'
import { call, get } from './api'
import { latest, listener, mine, run, send, session, shownBoard, type Touch } from './store'
import type { ActorRef, Event } from './types'

const idle = 5 * 60_000, together = 500, patience = 1500

type Seen = NonNullable<Event['seen']>
type Told = ReadonlyMap<number, Event>

let board: string | undefined
let present = false, arriving = false, loaded = false
let since = 0 // events after this one happen in front of somebody
let known = 0 // what was loaded goes up to this one
let active = 0, timer = 0
let batch: Seen | null = null, sending = 0
let during: Seen[] | null = null // what is seen while loading
const waiting = new Map<number, Event>()
const told = signal<Told>(new Map())
const last = (of: Told) => Math.max(...of.keys())

/** Whether the message is open. What was read in it is forgotten when it closes or the board is left. */
export const opened = signal(false)
/** Everything since `from`, seen or not, while the open message shows the recent changes. There is nothing in it until it has loaded. */
export const recent = signal<{ events: Told; from?: number; more?: boolean } | null>(null)
let read = 0 // somebody had the open message in front up to this one
const reading = () => { if (opened.value && here()) read = last(told.value) }

/** What came after this one is new to whoever already had the message on screen, and lights up like a card does. */
export const fresh = signal<{ after: number; touch: Touch } | null>(null)
let cooling = 0, up = 0

function tell(next: Told) {
  const was = told.value, before = last(was)
  told.value = next
  reading()
  if (!next.size) { clearTimeout(cooling); fresh.value = null; if (!recent.value) opened.value = false }
  else if (!was.size) up = Date.now()
  // What comes right after the first change came together with it.
  else if (Date.now() - up > 1000 && last(next) > before) {
    // More in a row keeps the light on, without starting over.
    if (fresh.value?.touch !== 'hot') fresh.value = { after: before, touch: 'hot' }
    cool()
  }
}
/** Nobody has seen it yet in a tab that is in the background, so it waits. */
function cool() {
  clearTimeout(cooling)
  if (fresh.value && !document.hidden) cooling = window.setTimeout(() => {
    fresh.value = { ...fresh.value!, touch: 'cool' }
    cooling = window.setTimeout(() => { fresh.value = null }, 400)
  }, 2600)
}

const within = (r: Seen, seq: number) => seq > r.after && seq <= r.through
const here = () => !document.hidden && document.hasFocus() && Date.now() - active < idle

/** Forgets what was seen, here or on another device. */
function saw(r: Seen) {
  during?.push(r)
  for (const seq of waiting.keys()) if (within(r, seq)) waiting.delete(seq)
  if ([...told.value.keys()].some((seq) => within(r, seq))) tell(new Map([...told.value].filter(([seq]) => !within(r, seq))))
}

function flush() {
  clearTimeout(sending); sending = 0
  if (!batch || !board) return
  // The page may be closing. If this fails, it is told once too often.
  call('POST', `/boards/${board}/activity/seen`, batch, true).catch(() => {})
  batch = null
}

function leave() {
  flush()
  present = false
}
function fold() { opened.value = false; recent.value = null }
/** The board is left, and not only for another window that may be next to it. */
function finish() {
  leave()
  if (!opened.value) return
  fold()
  if (!told.value.size) return
  const seen = { after: 0, through: read }
  saw(seen)
  // As above, it is told again if this fails.
  call('POST', `/boards/${board}/activity/seen`, seen, true).catch(() => {})
}

async function load() {
  const id = board!, seen: Seen[] = during = []
  loaded = true
  try {
    const v = await get<{ seq: number; events: Event[] }>(`/boards/${id}/activity?unseen=true`)
    if (id !== board) return
    // Lower than before means that the server went back to a backup.
    const later = v.seq < known ? [] : [...told.value.values()].filter((e) => e.seq > v.seq)
    known = v.seq
    since = Math.min(since, known)
    tell(new Map([...v.events, ...later].filter((e) => !seen.some((r) => within(r, e.seq))).map((e) => [e.seq, e])))
    for (const seq of told.value.keys()) waiting.delete(seq)
  } catch { if (id === board) loaded = false } finally {
    if (during === seen) during = null
  }
}

async function arrive() {
  if (!board || present || arriving || !here()) return
  const id = board
  arriving = true
  if (!loaded) load()
  // What was missed while the connection was down still counts as away.
  const now = await latest()
  arriving = false
  if (id !== board) return arrive()
  if (here()) { since = now; present = true; reading() }
}

/** Something was done on the page. */
function alive() {
  const now = Date.now()
  if (present && now - active < 1000) return
  // The computer may have slept, and then the timer didn't run.
  if (now - active >= idle) finish()
  active = now
  clearTimeout(timer)
  timer = window.setTimeout(finish, idle)
  arrive()
}

/** Says which board is on screen. */
export function watch(id: string | undefined) {
  if (id === board) return
  finish()
  board = id
  loaded = false
  known = since = 0
  waiting.clear()
  tell(new Map())
  if (!id) return
  load()
  arrive()
}

/** Opens the message. Only closing it folds it up again. */
export function show() { opened.value = true; reading() }

/** Opens the message with everything of the last days in it. Again it goes further back. */
export async function recall() {
  const id = board, from = recent.value?.from
  if (!from) { recent.value = { events: new Map() }; show() }
  const v = await send<{ events: Event[] }>('GET', `/boards/${id}/activity?before=${from ?? 0}`)
  if (id !== board || !recent.value) return
  if (!v) { if (!from) fold(); return }
  recent.value = { events: new Map([...v.events.filter((e) => !mine(e.actor)).map((e) => [e.seq, e] as const), ...recent.value.events]), from: v.events[0]?.seq ?? 1, more: v.events.length >= 500 }
}

export async function dismiss() {
  fold()
  if (!told.value.size) return
  const was = told.value, id = board, seen = { after: 0, through: last(was) }
  saw(seen)
  if (!await run('POST', `/boards/${id}/activity/seen`, seen) && id === board) tell(new Map([...was, ...told.value]))
}

/** A list. Its ID is empty when that isn't known. */
export interface Place { id: string; name: string; color: string }
export interface Line { seq: number; card?: string | undefined; title?: string | undefined; code?: string | undefined; actor: ActorRef; did: string; at: string; gone: boolean; place?: Place | undefined; comment?: string | undefined; excerpt?: string | undefined }
/** The list that something was done to, or that the card was in from then on, with the name that the server wrote. */
/** An event keeps the name and face somebody had then. This has the ones they have now. */
function named(a: ActorRef): ActorRef {
  const p = shownBoard(board ?? '').value?.people?.find((p) => p.id === a.personId)
  return !p ? a : a.automated ? { ...a, for: p.name } : { ...a, name: p.name, color: p.color, picture: p.picture }
}

/** Reads "with you" where the server has the name of whoever looks. */
const toMe = (e: Event, did: string) => e.assignee && mine(e.assignee) ? did.replace(/^(assigned this card to) .*/s, '$1 you') : e.type === 'board.shared' && e.changes?.some((c) => c.kind === 'member' && c.id === session.value.person?.id)
  ? did.replace(/^(shared this board with|changed what) .*?( can do here)?$/s, (_, start, end = '') => `${start} you${end}`) : did

function placeOf(e: Event, did: string): Place | undefined {
  const name = /^(?:moved this card to|(?:added|moved|archived|restored|deleted) the list|changed the (?:color|card limit) of the list) (.+)$/s.exec(did)?.[1] ?? ''
  return e.listId || name ? { id: e.listId ?? '', name, color: 'none' } : undefined
}
/** One line for each thing that was done, the newest first. The same thing done again only counts once, but each comment counts. */
const linesOf = (events: Iterable<Event>): Line[] => {
  const all = new Map<string, Line>()
  for (const e of events) for (const said of e.did!) {
    const did = toMe(e, said)
    const k = [e.cardId, e.actor.agentId ?? e.actor.personId ?? e.actor.name, did, /^(commented|(edited|deleted) a comment)/.test(did) && e.seq].join('\n')
    all.delete(k)
    all.set(k, { seq: e.seq, card: e.cardId, title: e.title, code: e.code, actor: named(e.actor), did, at: e.at, gone: e.type === 'card.deleted', place: placeOf(e, did), comment: e.commentId, excerpt: /comment|description/.test(did) ? e.excerpt : undefined })
  }
  return [...all.values()].reverse()
}
export const lines = computed(() => linesOf(told.value.values()))
/** What was seen before, among the recent changes. */
export const earlier = computed(() => linesOf([...recent.value?.events.values() ?? []].filter((e) => !told.value.has(e.seq))))

/** What just happened on the board, for screen readers. It is gone again after a while, so that nobody finds it later. */
export const news = signal<{ line: Line; at?: string }[]>([])
let soon: { line: Line; at?: string }[] = [], saying = 0
function say(e: Event) {
  const own = mine(e.actor), moved = e.type === 'card.moved' && own
  // A message in the corner says these.
  if (document.hidden || own && /\.(archived|deleted)$/.test(e.type) || !moved && !e.did?.length) return
  const cards = moved && shownBoard(board!).peek()?.seen.get(e.listId!), n = cards ? cards.findIndex((c) => c.id === e.cardId) + 1 : 0
  for (const line of linesOf([e.did?.length ? e : { ...e, did: ['moved this card'] }]).reverse()) soon.push({ line, ...(cards && n && { at: `, ${n} of ${cards.length}` }) })
  clearTimeout(saying)
  saying = window.setTimeout(() => {
    news.value = soon; soon = []
    saying = window.setTimeout(() => { news.value = [] }, 5000)
  }, 500)
}

function hear(e: Event) {
  if (e.boardId !== board) return
  if (e.seen) return saw(e.seen)
  say(e)
  // What the person does isn't told, whichever device it was on.
  if (mine(e.actor) || !e.did?.length) return
  if (recent.value) recent.value = { ...recent.value, events: new Map(recent.value.events).set(e.seq, e) }
  // The computer may have slept, and this can come before the timer does.
  if (present && !here()) leave()
  if (present && e.seq > since) {
    saw({ after: e.seq - 1, through: e.seq })
    batch = { after: batch?.after ?? e.seq - 1, through: e.seq }
    sending ||= window.setTimeout(flush, together)
  } else if (e.seq > known) {
    waiting.set(e.seq, e)
    setTimeout(() => { if (waiting.get(e.seq) === e) { waiting.delete(e.seq); tell(new Map(told.value).set(e.seq, e)) } }, patience)
  }
}

export function startRecap() {
  listener.event = hear
  listener.missed = () => { if (board) load() }
  active = Date.now()
  timer = window.setTimeout(finish, idle)
  for (const what of ['pointerdown', 'pointermove', 'keydown', 'wheel', 'focus']) addEventListener(what, alive, { passive: true, capture: true })
  addEventListener('blur', (e) => { if (e.target === window) leave() })
  document.addEventListener('visibilitychange', () => { if (document.hidden) finish(); else { alive(); if (fresh.value?.touch === 'hot') cool() } })
}
