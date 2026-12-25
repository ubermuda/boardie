// What agents and scripts did on a board while nobody was looking at it.
// Someone is away when the window isn't in front, or after five minutes of
// nothing.
//
// The server keeps what was seen, for all devices together. The device that
// has the board in front says so for what happens there. The others wait a
// moment before they tell something, so that this can come first.
import { computed, signal } from '@preact/signals'
import { call, get } from './api'
import { latest, listener, run, type Touch } from './store'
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

/** What came after this one is new to whoever already had the message on screen, and lights up like a card does. */
export const fresh = signal<{ after: number; touch: Touch } | null>(null)
let cooling = 0, up = 0

function tell(next: Told) {
  const was = told.value, last = Math.max(...was.keys())
  told.value = next
  if (!next.size) { clearTimeout(cooling); fresh.value = null }
  else if (!was.size) up = Date.now()
  // What comes right after the first change came together with it.
  else if (Date.now() - up > 1000 && Math.max(...next.keys()) > last) {
    // More in a row keeps the light on, without starting over.
    if (fresh.value?.touch !== 'hot') fresh.value = { after: last, touch: 'hot' }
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
  if (here()) { since = now; present = true }
}

/** Something was done on the page. */
function alive() {
  const now = Date.now()
  if (present && now - active < 1000) return
  // The computer may have slept, and then the timer didn't run.
  if (now - active >= idle) leave()
  active = now
  clearTimeout(timer)
  timer = window.setTimeout(leave, idle)
  arrive()
}

/** Says which board is on screen. */
export function watch(id: string | undefined) {
  if (id === board) return
  leave()
  board = id
  loaded = false
  known = since = 0
  waiting.clear()
  tell(new Map())
  if (!id) return
  load()
  arrive()
}

export async function dismiss() {
  const was = told.value, id = board, seen = { after: 0, through: Math.max(...was.keys()) }
  saw(seen)
  if (!await run('POST', `/boards/${id}/activity/seen`, seen) && id === board) tell(new Map([...was, ...told.value]))
}

/** A list. Its ID is empty when that isn't known. */
export interface Place { id: string; name: string; color: string }
export interface Line { seq: number; card?: string | undefined; title?: string | undefined; code?: string | undefined; actor: ActorRef; did: string; at: string; gone: boolean; place?: Place | undefined; comment?: string | undefined; excerpt?: string | undefined }
/** The list that something was done to, or that the card was in from then on, with the name that the server wrote. */
function placeOf(e: Event, did: string): Place | undefined {
  const name = /^(?:moved this card to|(?:added|moved|archived|restored|deleted) the list|changed the (?:color|card limit) of the list) (.+)$/s.exec(did)?.[1] ?? ''
  return e.listId || name ? { id: e.listId ?? '', name, color: 'none' } : undefined
}
/** One line for each thing that was done, the newest first. The same thing done again only counts once, but each comment counts. */
export const lines = computed((): Line[] => {
  const all = new Map<string, Line>()
  for (const e of told.value.values()) for (const did of e.did!) {
    const k = [e.cardId, e.actor.name, did, /^(commented|(edited|deleted) a comment)/.test(did) && e.seq].join('\n')
    all.delete(k)
    all.set(k, { seq: e.seq, card: e.cardId, title: e.title, code: e.code, actor: e.actor, did, at: e.at, gone: e.type === 'card.deleted', place: placeOf(e, did), comment: e.commentId, excerpt: /comment|description/.test(did) ? e.excerpt : undefined })
  }
  return [...all.values()].reverse()
})

function hear(e: Event) {
  if (e.boardId !== board) return
  if (e.seen) return saw(e.seen)
  // What the person does isn't told, whichever device it was on.
  if (!e.actor.automated || !e.did?.length) return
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
  timer = window.setTimeout(leave, idle)
  for (const what of ['pointerdown', 'pointermove', 'keydown', 'wheel', 'focus']) addEventListener(what, alive, { passive: true, capture: true })
  addEventListener('blur', (e) => { if (e.target === window) leave() })
  document.addEventListener('visibilitychange', () => { if (document.hidden) leave(); else { alive(); if (fresh.value?.touch === 'hot') cool() } })
}
