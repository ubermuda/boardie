// A card that somebody else moved, or that was moved with the keyboard or the
// list dropdown, glides from its old place to its new one. The store says that
// a card is about to move, while the page still shows the old place. Once the
// page has changed, a picture of the card travels, and the card itself waits
// unseen in its new place, where it can be used at once.
import { drag, dropped } from './drag'
import { aboutToMove } from './store'

const time = 380, room = 260, most = 8 // more at once would only be a blur
const px = (v: string) => parseFloat(v) || 0
const ease = (t: number) => t < .5 ? 4 * t ** 3 : 1 - (2 - 2 * t) ** 3 / 2

interface Spot { x: number; y: number; w: number; h: number; /** Scrolled away, or in a collapsed list. */ hidden: boolean; shut: boolean }
interface Start { from: Spot; el: HTMLElement | null; box: Element | null; next: HTMLElement | null; prev: HTMLElement | null; /** The first one in view, in a list that is scrolled. */ edge: boolean; at: number }
interface Flight { picture: HTMLElement; now: Spot; stop: () => void }

const starts = new Map<string, Start>()
const flights = new Map<string, Flight>()
export const pictures = new WeakSet<Node>()

const cardEl = (id: string) => document.querySelector<HTMLElement>(`[data-card="${id}"]`)
const near = (el: Element, way: 'nextElementSibling' | 'previousElementSibling') => {
  let x = el[way]
  while (x && !x.matches('[data-card]')) x = x[way]
  return x as HTMLElement | null
}

/** Where a card is seen. What is scrolled away counts as at the edge of its list. */
function spot(el: HTMLElement): Spot {
  const r = el.getBoundingClientRect()
  if (el.dataset.shut) return { x: r.left, y: r.top, w: r.width, h: r.height, hidden: true, shut: true }
  const b = el.parentElement!.getBoundingClientRect()
  const hidden = r.bottom <= b.top || r.top >= b.bottom
  return { x: r.left, y: hidden ? Math.max(b.top, Math.min(r.top, b.bottom - r.height)) : r.top, w: r.width, h: r.height, hidden, shut: false }
}

aboutToMove.tell = (id, list) => {
  if (drag.peek() || dropped()) return
  const el = cardEl(id), place = el ?? document.querySelector<HTMLElement>(`[data-list="${list}"][data-shut]`)
  if (!place) return
  const prev = el && near(el, 'previousElementSibling')
  starts.set(id, { from: flights.get(id)?.now ?? spot(place), el, box: el?.parentElement ?? null, next: el && near(el, 'nextElementSibling'), prev, edge: !!prev && !seen(prev, el!.parentElement!, 8), at: performance.now() })
}

/** While the board is filtered, its cards come and go in a way of their own, see filter.tsx. */
export const still = { on: false }

export const forget = () => { starts.clear(); for (const f of [...flights.values()]) f.stop() }

/** Starts what has moved by now. Gives back the cards, old and new, that need no fade. */
export function takeOff(): Set<Node> {
  const taken = new Set<Node>(), ready: [string, Start, HTMLElement, HTMLElement | null][] = []
  for (const [id, s] of starts) {
    const el = cardEl(id), late = performance.now() - s.at > 200
    const same = el ? el === s.el && el.parentElement === s.box && near(el, 'nextElementSibling') === s.next && near(el, 'previousElementSibling') === s.prev : !!s.el?.isConnected || !s.el
    if (same) { if (late) starts.delete(id); continue }
    starts.delete(id)
    const to = el ?? shutHome(id)
    if (to && !late) ready.push([id, s, to, el])
  }
  if (ready.length > 4) return taken
  for (const [id, s, to, el] of ready) {
    const old = flights.get(id)
    if (!old && flights.size >= most) continue
    old?.stop()
    if (el) el.style.contentVisibility = 'visible' // its real height, also when it was never on screen
    const end = spot(to), off = (p: Spot) => p.x + p.w < 0 || p.x > innerWidth
    if (s.from.hidden && end.hidden || off(s.from) && off(end)) { if (el) el.style.contentVisibility = ''; continue }
    if (s.el && !s.el.isConnected) taken.add(s.el)
    if (el) taken.add(el)
    fly(id, s, to, el)
  }
  return taken
}

/** The collapsed list a card has gone into. */
function shutHome(id: string) {
  const list = aboutToMove.listOf(id)
  return list ? document.querySelector<HTMLElement>(`[data-list="${list}"][data-shut]`) : null
}

const seen = (el: Element, box: Element, least = 0) => {
  if (box.scrollHeight <= box.clientHeight + 1) return true
  const r = el.getBoundingClientRect(), b = box.getBoundingClientRect()
  return r.bottom > b.top + least && r.top < b.bottom
}

function fly(id: string, s: Start, to: HTMLElement, el: HTMLElement | null) {
  const { from } = s, moves: Animation[] = []
  const picture = (el ?? s.el!).cloneNode(true) as HTMLElement
  pictures.add(picture)
  picture.classList.remove('hot', 'cool')
  picture.classList.add('fly')
  for (const a of ['data-card', 'data-list', 'href', 'style']) picture.removeAttribute(a)
  picture.inert = true
  picture.setAttribute('aria-hidden', 'true')
  const wide = from.shut ? el!.offsetWidth : from.w
  document.querySelector('.kb')!.append(picture)

  // The old gap closes and the new one opens at the same time.
  const make = (x: HTMLElement, side: 'marginTop' | 'marginBottom', size: number) => {
    const now = px(getComputedStyle(x)[side])
    moves.push(x.animate({ [side]: [now + size + 'px', now + 'px'] }, { duration: room, easing: 'ease-in-out' }))
  }
  const box = s.box?.isConnected ? s.box : null, gap = 10
  const below = s.next?.isConnected && s.next.parentElement === box ? s.next : null, above = s.prev?.isConnected && s.prev.parentElement === box ? s.prev : null
  const closes = below ?? above
  if (el && seen(el, el.parentElement!)) make(el, 'marginBottom', -el.offsetHeight - gap)
  // What is below the first one in view holds still, so there is no gap to close.
  if (box && closes && s.el && !s.from.hidden && !s.edge && seen(closes, box)) make(closes, below ? 'marginTop' : 'marginBottom', from.h + gap)

  const hold = el?.animate({ opacity: [0, 0] }, { duration: 1e6 })
  const start = performance.now()
  let frame = 0
  const flight: Flight = { picture, now: from, stop: () => {
    cancelAnimationFrame(frame)
    flights.delete(id)
    picture.remove()
    hold?.cancel()
    for (const m of moves) m.cancel()
    if (el) el.style.contentVisibility = ''
  } }
  const step = () => {
    if (!to.isConnected || document.hidden) return flight.stop()
    const t = Math.min(1, (performance.now() - start) / time), k = ease(t), end = spot(to)
    const small = (p: Spot) => p.shut ? .2 : 1
    // Into a collapsed list it shrinks towards the middle of its title.
    const x = (p: Spot) => p.shut ? p.x + p.w / 2 - wide * .1 : p.x, y = (p: Spot) => p.shut ? p.y + 40 : p.y
    const mix = (a: number, b: number) => a + (b - a) * k
    flight.now = { x: mix(x(from), x(end)), y: mix(y(from), y(end)), w: end.shut ? from.w : end.w, h: from.h, hidden: false, shut: false }
    picture.style.width = (end.shut ? wide : mix(wide, end.w)) + 'px'
    picture.style.transform = `translate(${flight.now.x}px, ${flight.now.y}px) scale(${mix(small(from), small(end))})`
    picture.style.opacity = String(Math.min(from.hidden ? t * 4 : 1, end.hidden ? (1 - t) * 3 : 1, 1))
    if (t < 1) { frame = requestAnimationFrame(step); return }
    flight.stop()
    // The highlight waits for the card.
    if (el?.matches('.hot')) el.animate([{ boxShadow: '0 0 #0000', backgroundColor: 'var(--card)' }, {}], { duration: 300, easing: 'ease-out' })
  }
  flights.set(id, flight)
  step()
}
