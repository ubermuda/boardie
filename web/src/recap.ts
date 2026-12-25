// What others changed on a board while nobody was looking at it here. Someone
// is away when the window isn't in front, or after five minutes of nothing.
//
// Each board keeps marks in this browser: the numbers of the events between
// which somebody was away, in pairs, and then the last event that was seen.
// Tabs share them, so what was seen in one isn't told again in another.
import { computed, signal } from '@preact/signals'
import { caller, get } from './api'
import { latest, listener } from './store'
import type { ActorRef, Event } from './types'

const idle = 5 * 60_000

let board: string | undefined
let marks: number[] = []
let present = false, loaded = false, arriving = false
let active = 0, timer = 0
const told = signal<ReadonlyMap<number, Event>>(new Map())

const key = (id: string) => 'seen:' + id
function kept(id: string): number[] | null {
  try {
    const m = JSON.parse(localStorage.getItem(key(id))!)
    return Array.isArray(m) && m.length % 2 && m.every(Number.isFinite) ? m : null
  } catch { return null }
}
const save = () => { if (board) try { localStorage.setItem(key(board), JSON.stringify(marks)) } catch { /* full, or not allowed */ } }

const last = () => marks[marks.length - 1]!
const missed = (seq: number) => {
  for (let i = 0; i + 1 < marks.length; i += 2) if (seq > marks[i]! && seq <= marks[i + 1]!) return true
  return !present && seq > last()
}
const worth = (e: Event) => e.boardId === board && !!e.did?.length && e.client !== caller.id && missed(e.seq)

/** Forgets the times away in which nothing happened. */
function tidy() {
  const seqs = [...told.value.keys()], out: number[] = []
  for (let i = 0; i + 1 < marks.length; i += 2) if (seqs.some((s) => s > marks[i]! && s <= marks[i + 1]!)) out.push(marks[i]!, marks[i + 1]!)
  marks = [...out, last()]
}

const here = () => !document.hidden && document.hasFocus() && Date.now() - active < idle

function leave() {
  if (!present) return
  tidy()
  present = false
  save()
}

async function load() {
  const id = board!
  const v = await get<{ seq: number; events: Event[] }>(`/boards/${id}/activity?after=${marks[0]}`)
  if (id !== board) return 0
  const all = new Map(told.value)
  for (const e of v.events) if (worth(e)) all.set(e.seq, e)
  told.value = new Map([...all].sort(([a], [b]) => a - b))
  loaded = true
  return v.seq
}

async function arrive() {
  if (!board || !marks.length || present || arriving || !here()) return
  const id = board
  arriving = true
  try {
    const head = loaded ? 0 : await load()
    const now = Math.max(head, await latest())
    if (id === board && here()) {
      const from = last()
      // Lower than before means that the server went back to a backup.
      if (now < from) { marks = [now]; told.value = new Map() }
      else if (now > from) marks.splice(-1, 1, from, now, now)
      present = true
      save()
    }
  } catch { /* tried again at the next sign of life */ } finally {
    arriving = false
    if (id !== board) arrive()
  }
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
  told.value = new Map()
  if (!id) return
  const m = kept(id)
  marks = m ?? []
  loaded = !m
  if (m) return void arrive()
  // Nothing to tell on a first visit.
  latest().then((seq) => { if (id === board) { marks = [seq]; save(); arrive() } })
}

export function dismiss() {
  marks = [Math.max(last(), ...told.value.keys())]
  told.value = new Map()
  save()
}

export interface Line { card?: string | undefined; title?: string | undefined; code?: string | undefined; actor: ActorRef; did: string; at: string; gone: boolean }
/** One line for each thing that was done, the newest first. The same thing done again only counts once. */
export const lines = computed((): Line[] => {
  const all = new Map<string, Line>()
  for (const e of told.value.values()) for (const did of e.did!) {
    const k = [e.cardId, e.actor.name, did].join('\n')
    all.delete(k)
    all.set(k, { card: e.cardId, title: e.title, code: e.code, actor: e.actor, did, at: e.at, gone: e.type === 'card.deleted' })
  }
  return [...all.values()].reverse()
})

function hear(e: Event) {
  if (!marks.length) return
  if (worth(e)) told.value = new Map(told.value).set(e.seq, e)
  if (present && e.seq > last()) { marks[marks.length - 1] = e.seq; save() }
}

export function startRecap() {
  try { localStorage.setItem('browser', caller.id = localStorage.getItem('browser') ?? [...crypto.getRandomValues(new Uint8Array(12))].map((b) => b.toString(36)).join('')) } catch { /* its own changes are told too */ }
  listener.event = hear
  listener.missed = () => { loaded = false; if (board && marks.length) load().catch(() => {}) }
  active = Date.now()
  timer = window.setTimeout(leave, idle)
  for (const what of ['pointerdown', 'pointermove', 'keydown', 'wheel', 'focus']) addEventListener(what, alive, { passive: true, capture: true })
  addEventListener('blur', (e) => { if (e.target === window) leave() })
  document.addEventListener('visibilitychange', () => document.hidden ? leave() : alive())
  addEventListener('storage', (e) => {
    if (!board || e.key !== key(board) || present) return
    marks = kept(board) ?? marks
    if (marks.length) told.value = new Map([...told.value].filter(([seq]) => missed(seq)))
  })
}
