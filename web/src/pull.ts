// On a phone, search is above the page, and comes down with the finger that pulls. What scrolls
// under the finger has to be at its top, so that scrolling back up never turns into it. The page
// makes way at the bottom. Opened or closed in another way, it slides the same. A hint says that
// there is something to pull, where there is room.
import { find } from './app'
import { drag } from './drag'
import { calm } from './motion'

/** How far a finger has to pull, in pixels. Less than that puts search back. */
const enough = 120
const phone = matchMedia('(max-width: 680px) and (pointer: coarse)')
/** `fast` is the speed of the finger at the moment `t`, in pixels per millisecond. */
let held: { x: number; y: number; to: number; fast: number; t: number; pulls?: boolean; el?: HTMLElement } | null = null
/** A finger let go too early, before search was there. */
let late = false
// How much of search is on the screen, from 0 to 1, or will be once it has arrived.
let at = 0, from = 0, goes: Animation[] = []

/** Where everything is while this much of search is in sight. The filters stay close to the field at first, because that comes in before them. */
function spots(el: HTMLElement, p: number) {
  const tall = el.offsetHeight, box = el.querySelector('.found:has(.panel)'), parts = [...box?.children ?? []]
  const room = box ? Math.max(0, box.clientHeight - 28 - parts.at(-1)!.getBoundingClientRect().bottom + parts[0]!.getBoundingClientRect().top) : 0
  return [[el, `0 ${(p - 1) * 100}%`], ...parts.map((x) => [x, `0 ${room * (1 - p * p)}px`]), ...[...document.querySelectorAll('.held, .frow')].map((x) => [x, `0 ${p * tall}px`])] as [HTMLElement, string][]
}

/** Search comes in all the way, or leaves, from where it is. */
export function slide(el: HTMLElement, to: 0 | 1, done = () => {}) {
  const gone = goes[0]?.effect?.getComputedTiming().progress
  from = gone == null ? at : from + (at - from) * gone
  at = to
  for (const a of goes) a.cancel()
  goes = []
  if (calm.matches) return done()
  const end = spots(el, to)
  goes = spots(el, from).map(([x, translate], i) => x.animate({ translate: [translate, end[i]![1]] }, { duration: to ? 320 : 240, easing: 'cubic-bezier(.2, .8, .2, 1)', fill: to || !el.contains(x) ? 'none' : 'forwards' }))
  goes[0]!.finished.then(done, done)
}

/** Search was opened. A finger holds it, or it comes in by itself. */
export function opened(el: HTMLElement) {
  if (held?.pulls) { held.el = el; hold() }
  else if (late) shut(el)
  else { if (goes[0]?.playState !== 'running') at = 0; slide(el, 1) }
}
const shut = (el: HTMLElement) => el.dispatchEvent(new Event('cancel'))

function hold() {
  const { el, y, to } = held!
  if (!el) return
  at = Math.min(1, Math.max(0, to - y) / el.offsetHeight)
  for (const [x, translate] of spots(el, at)) x.style.translate = translate
}

/** The finger is gone. Closing it is seen by motion.ts, which slides it back out. */
function back(go = false) {
  const { el, pulls } = held!
  held = null
  if (!pulls) return
  late = !el && !go
  if (!el) return
  for (const [x] of spots(el, at)) x.style.translate = ''
  go ? slide(el, 1) : shut(el)
}

function start(e: TouchEvent) {
  if (held) return back() // a second finger
  const on = e.target as Element, page = on.closest('.held'), { clientX: x, clientY: y } = e.touches[0]!
  if (!page || e.touches.length > 1 || !phone.matches || document.querySelector('dialog[open], .pop') || on.closest('input, textarea') || 'keys' in document.documentElement.dataset) return
  for (let el = on; el !== page; el = el.parentElement!) if (el.scrollTop > 0) return
  held = { x, y, to: y, fast: 0, t: e.timeStamp }
}

function move(e: TouchEvent) {
  if (!held) return
  const { clientX, clientY } = e.touches[0]!, down = clientY - held.y
  // A card that was held long enough is in the hand now.
  if (drag.peek() || !e.cancelable) return back()
  if (!held.pulls) {
    if (!down && clientX === held.x) return
    if (down <= Math.abs(clientX - held.x)) { held = null; return }
    for (const a of goes) a.cancel()
    held.pulls = true
    late = false
    find()
  }
  e.preventDefault()
  held.fast = (clientY - held.to) / Math.max(1, e.timeStamp - held.t)
  held.to = clientY
  held.t = e.timeStamp
  hold()
}

function end(e: TouchEvent) {
  // Who pushes it back up doesn't want it, however far it came.
  if (held) back(e.type === 'touchend' && held.to - held.y >= enough && !(held.fast < -.3 && e.timeStamp - held.t < 80))
}

addEventListener('touchstart', start, { passive: true })
addEventListener('touchmove', move, { passive: false })
addEventListener('touchend', end)
addEventListener('touchcancel', end)

// The hint, at the bottom of a board and of the page with all boards. It is only there while
// nothing else is: what is in its way is seen by the browser, also while lists slide, fold, or grow.
function put() {
  const el = document.createElement('div')
  el.className = 'pulls pull hint off'
  el.ariaHidden = 'true'
  el.append(document.querySelector('.look svg')!.cloneNode(true), 'Pull down to search or filter')
  return el
}
let hint: HTMLElement | undefined, eyes: IntersectionObserver | undefined
const inWay = new Set<Element>()
function look() {
  const page = document.querySelector('.held:has(> .lists, .tiles, :not(.fy) > .empty)')
  if (!page || !phone.matches) return
  hint ??= put()
  if (hint.parentNode !== page) page.append(hint)
  for (const el of page.querySelectorAll('.list, .addl, .tiles, .empty')) eyes!.observe(el)
}
function watch() {
  eyes?.disconnect()
  inWay.clear()
  // The bar, up to 69 px high, and the hint above it. Only as wide as its words (196 px): the
  // next list always reaches into the screen beside it, and is not in its way.
  const middle = Math.min(innerWidth, 412) / 2
  eyes = new IntersectionObserver((all) => {
    for (const { target, isIntersecting } of all) inWay[isIntersecting ? 'add' : 'delete'](target)
    hint?.classList.toggle('off', !!inWay.size)
  }, { rootMargin: `${126 - innerHeight}px ${middle + 98 - innerWidth}px 0px ${98 - middle}px` })
  look()
}
addEventListener('resize', watch)
new MutationObserver(look).observe(document.getElementById('app')!, { childList: true, subtree: true })
watch()
