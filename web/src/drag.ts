// Dragging cards, lists, and boards. A mouse drags at once, a finger after a short
// hold, so that swiping still scrolls. A finger that then lets go without having
// moved asks for the menu instead.
import { signal } from '@preact/signals'
import { moveCard, moveList } from './actions'
import { canEdit } from './store'

export interface Drag { kind: 'card' | 'list' | 'board'; id: string; title: string; w: number; h: number
  /** For a board: what it is in, the page or a menu, and a picture of it. */
  box?: HTMLElement; copy?: Node
  /** Something else in a box than a board, with its own way to save. */
  move?: Move | undefined }
export type Move = (id: string, index: number) => void
export interface Over { list?: string; index: number }
export const drag = signal<Drag | null>(null)
export const over = signal<Over | null>(null)

interface Hold extends Drag { board: string; x: number; y: number; ox: number; oy: number; touch: boolean; at: number; live: boolean; moved: boolean; sx: number; sy: number; menu?: Menu }
type Menu = (card: HTMLElement, x: number, y: number) => void
let held: Hold | null = null
/** How long a finger holds before it drags, in milliseconds. */
const hold = 260
let timer = 0, frame = 0, justDropped = -80
export const ghost: { el: HTMLElement | null } = { el: null }

/** True right after a drop, when the browser also sends a click. */
export const dropped = () => performance.now() - justDropped < 80

export const holding = () => !!held

// Phones give a tap that lands just beside a button to that button. That is
// too easy next to a collapsed list, where there is a lot of empty board. Screen
// readers click without touching anything, and that counts.
let touched: { at: number; on: EventTarget | null } = { at: -Infinity, on: null }
globalThis.document?.addEventListener('pointerdown', (e) => { touched = { at: e.timeStamp, on: e.pointerType === 'touch' ? e.target : null } }, true)
/** True for a click on something that wasn't what the finger touched. */
export const missed = (e: MouseEvent) => !!touched.on && e.timeStamp - touched.at < 1000 && !(e.currentTarget as Element).contains(touched.on as Node)

export function press(e: PointerEvent, kind: Drag['kind'], board: string, menu?: Menu, save?: Move) {
  // On a Mac, a click with Control is a right click.
  if (e.button || e.ctrlKey || held) return
  const on = e.target as Element, inBox = kind === 'board'
  if (kind !== 'card' && on.closest('.ico, input')) return
  if (inBox && !arrange.where) return
  const el = (inBox ? on : e.currentTarget as Element).closest<HTMLElement>(`[data-${kind}]`)
  if (!el) return
  const r = el.getBoundingClientRect()
  held = { kind, board, id: el.dataset[kind]!, title: el.dataset.title ?? '', x: e.clientX, y: e.clientY, ox: e.clientX - r.left, oy: e.clientY - r.top, w: r.width, h: r.height, touch: e.pointerType === 'touch' && !on.closest('.grip'), at: e.timeStamp, live: false, moved: false, sx: e.clientX, sy: e.clientY, menu, move: save, ...(inBox && { box: el.parentElement!, copy: el.cloneNode(true) }) }
  if (held.touch) timer = window.setTimeout(lift, hold)
  addEventListener('pointermove', move)
  addEventListener('pointerup', up)
  addEventListener('pointercancel', cancel)
  addEventListener('touchmove', still, { passive: false })
  addEventListener('contextmenu', still)
  addEventListener('keydown', escape, true)
}

/** Escape puts it back, and does nothing else then. */
const escape = (e: KeyboardEvent) => {
  if (!held?.live || e.key !== 'Escape') return
  e.stopImmediatePropagation(); e.preventDefault()
  end()
  // Letting go after that isn't a click.
  addEventListener('pointerup', () => { justDropped = performance.now() }, { once: true })
}

const still = (e: Event) => { if (held?.live || e.type === 'contextmenu' && held?.touch) e.preventDefault() }

function lift() {
  const d = held
  if (!d || d.live) return
  if (!canEdit()) return end()
  d.live = true
  // The first place is worked out before anything moves on the page.
  over.value = where(d)
  drag.value = { kind: d.kind, id: d.id, title: d.title, w: d.w, h: d.h, ...(d.box && { box: d.box, copy: d.copy! }) }
  document.body.classList.add('dragging')
  if (!d.box) loosen()
  frame = requestAnimationFrame(step)
}

function step(now: number) {
  const d = held
  if (!d?.live) return
  if (ghost.el) { ghost.el.style.translate = `${d.x - d.ox}px ${d.y - d.oy}px`; ghost.el.style.transformOrigin = `${d.ox}px ${d.oy}px` }
  // Nothing scrolls under a finger that may only want the menu.
  if (d.moved || !d.touch) scroll(d, now)
  const o = where(d), p = over.peek()
  if (o && (!p || o.list !== p.list || o.index !== p.index)) over.value = o
  frame = requestAnimationFrame(step)
}

let last = 0, since = 0
/** Scrolls when something is held near an edge, and faster after a second, for a long list. */
function scroll(d: Hold, now: number) {
  const took = Math.min(now - last, 50) / 1000, held = Math.max(0, now - since - 1000)
  last = now
  const near = (from: number, to: number, at: number) => at > to - 48 ? Math.min(1, (at - to + 48) / 48) : at < from + 48 ? -Math.min(1, (from + 48 - at) / 48) : 0
  const lists = document.querySelector('.lists')
  if (lists && !d.box) { const r = lists.getBoundingClientRect(); lists.scrollLeft += 960 * took * near(r.left, r.right, d.x) }
  const at = over.peek()?.list
  const cards = d.box ? d.box.closest('.some, .page') : at && document.querySelector(`[data-list="${at}"] .cards`)
  if (!cards) { since = now; return }
  const r = cards.getBoundingClientRect(), by = near(r.top, r.bottom, d.y)
  if (!by) since = now
  else cards.scrollTop += 840 * took * by * Math.min(5, 1 + held / 500)
}

/** What the others do when the card or list in the hand would go to another place. It looks at
 *  a list or the board before the page changes, and gives back what to do after. See aside.ts. */
export const makeRoom: { in?: (box: HTMLElement, held: Drag | null) => () => void } = {}

/** What only boards need, see arrange.ts. It loads later. */
export const arrange: { where?: (box: HTMLElement, x: number, y: number, top: number) => Over; move?: Move; /** The same for the views of a board. */ view?: (board: string, ...to: Parameters<Move>) => void; key?: (e: KeyboardEvent, all: { id: string; name: string }[], move?: Move) => string | undefined } = {}

/** The cards and lists that slide to their place at the moment. */
export const slides = new WeakMap<Element, Animation>()

/** How far something still has to slide. */
export function shift(el: Element) {
  const [x = 0, y = 0] = slides.has(el) ? getComputedStyle(el).translate.split(' ').map((v) => parseFloat(v) || 0) : []
  return { x, y }
}

/** The place something slides to, which is what counts for the next move. Otherwise a card on its way could take the one in the hand back. */
export function place(el: Element) {
  const r = el.getBoundingClientRect(), { x, y } = shift(el)
  return new DOMRect(r.x - x, r.y - y, r.width, r.height)
}

function where(d: Hold): Over | null {
  if (d.box) return arrange.where?.(d.box, d.x, d.y, d.y - d.oy) ?? null
  const cols = [...document.querySelectorAll<HTMLElement>('[data-list]')]
  if (d.kind === 'list') {
    let index = 0
    for (const c of cols) {
      if (c.dataset.list === d.id) continue
      const r = place(c)
      if (d.x > r.left + r.width / 2) index++
    }
    return { index }
  }
  let best: HTMLElement | null = null, gap = Infinity
  for (const c of cols) {
    const r = place(c), g = d.x < r.left ? r.left - d.x : d.x > r.right ? d.x - r.right : 0
    if (g < gap) { gap = g; best = c }
  }
  if (!best) return null
  if (best.dataset.shut) return { list: best.dataset.list!, index: -1 }
  // Cards are in order from top to bottom, so half of them can be skipped each time.
  const cards = best.querySelectorAll(`[data-card]:not([data-card="${d.id}"])`)
  let lo = 0, hi = cards.length
  while (lo < hi) {
    const mid = (lo + hi) >> 1, r = place(cards[mid]!)
    if (d.y > r.top + r.height / 2) lo = mid + 1
    else hi = mid
  }
  return { list: best.dataset.list!, index: lo }
}

function move(e: PointerEvent) {
  const d = held
  if (!d) return
  const far = Math.hypot(e.clientX - d.x, e.clientY - d.y)
  if (!d.live) {
    // On a busy page this can come before the timer, though the finger held long enough.
    if (d.touch ? e.timeStamp - d.at < hold : far < 6) { if (d.touch && far > 9) end(); return }
    lift()
  }
  d.x = e.clientX; d.y = e.clientY
  // Back where it started is still a drag: that is how one is taken back.
  if (Math.hypot(d.x - d.sx, d.y - d.sy) > 10) d.moved = true
}

function up() {
  const d = held, o = over.peek()
  if (!d?.live) return end()
  justDropped = performance.now()
  if (d.touch && !d.moved && d.menu) {
    end()
    const el = document.querySelector<HTMLElement>(`[data-card="${d.id}"]`)
    if (el) d.menu(el, d.x, d.y)
    return
  }
  // One render: the card leaves the hand and lands in the same frame.
  if (o) { if (d.kind === 'card') { moveCard(d.board, d.id, o.list!, o.index, o.index < 0); if (o.index < 0) landed(o.list!) } else if (d.box) (d.move ?? arrange.move!)(d.id, o.index); else moveList(d.board, d.id, o.index) }
  end()
}

/** A collapsed list can't show the card that went in, so its number does. */
function landed(list: string) {
  if (matchMedia('(prefers-reduced-motion: reduce)').matches) return
  requestAnimationFrame(() => document.querySelector(`[data-list="${list}"][data-shut] .open > span`)?.animate({ scale: [1, 1.5, 1] }, { duration: 380, easing: 'ease-out' }))
}

// On a phone the board always rests with a list at its edge. That is off while
// something is held, because then the board scrolls bit by bit, and while a list
// folds, or it would jump along with what changes size.
let row: HTMLElement | null = null, from = 0, resting = 0
export function loosen() {
  clearTimeout(resting)
  row = document.querySelector('.lists')
  if (row) { row.style.scrollSnapType = 'none'; from = row.scrollLeft }
}

/** Glides to a list, or to the next one where the board can rest. After a while, unless it was scrolled by then, or at once. */
export function settle(list: string, after = 0) {
  const el = row, snap = () => { if (el) el.style.scrollSnapType = '' }
  if (!el || !after && el.scrollLeft === from || !matchMedia('(max-width: 680px)').matches) return snap()
  // Also at once is after the next render, when a list that was moved is in its new place.
  resting = window.setTimeout(() => {
    if (after && el.scrollLeft !== from) return snap()
    let to = el.querySelector(`[data-list="${list}"]`)
    while (to && getComputedStyle(to).scrollSnapAlign === 'none') to = to.nextElementSibling
    to?.scrollIntoView({ block: 'nearest', inline: 'start', behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' })
    resting = window.setTimeout(snap, 600)
  }, after)
}

export function cancel() { end() }

function end() {
  if (held?.live && !held.box) settle(over.peek()?.list ?? held.id)
  clearTimeout(timer)
  cancelAnimationFrame(frame)
  held = null
  drag.value = null
  over.value = null
  document.body.classList.remove('dragging')
  removeEventListener('pointermove', move)
  removeEventListener('pointerup', up)
  removeEventListener('pointercancel', cancel)
  removeEventListener('touchmove', still)
  removeEventListener('contextmenu', still)
  removeEventListener('keydown', escape, true)
}
