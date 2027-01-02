// On a phone, search opens when the page is pulled down. What scrolls under the finger has to
// be at its top, so that scrolling back up never turns into it. A hint says so, where there is room.
import { find } from './app'
import { drag } from './drag'
import { calm } from './motion'

/** How far the page has to come down, and how far it can at most. It lags behind the finger, more and more. */
const enough = 64, most = 120
const phone = matchMedia('(max-width: 680px) and (pointer: coarse)')
let held: { page: HTMLElement; x: number; y: number; sign?: HTMLElement; far: number } | null = null

const words = 'Pull down to search or filter'
function put(name: string) {
  const el = document.createElement('div')
  el.className = 'pulls pull ' + name
  el.ariaHidden = 'true'
  el.append(document.querySelector('.look svg')!.cloneNode(true), words)
  return el
}

/** The page goes back to its place, also while search opens over it. */
function back() {
  const { page, sign } = held!
  held = null
  if (!sign) return
  const time = { duration: calm.matches ? 0 : 180, easing: 'ease-out' }
  page.animate({ translate: [page.style.translate, '0 0'] }, time)
  page.style.translate = ''
  sign.animate({ opacity: 0 }, { ...time, fill: 'forwards' }).onfinish = () => sign.remove()
}

function start(e: TouchEvent) {
  if (held) return back() // a second finger
  const on = e.target as Element, page = on.closest<HTMLElement>('.held'), { clientX: x, clientY: y } = e.touches[0]!
  if (!page || e.touches.length > 1 || !phone.matches || document.querySelector('dialog[open], .pop') || on.closest('input, textarea') || 'keys' in document.documentElement.dataset) return
  for (let el = on; el !== page; el = el.parentElement!) if (el.scrollTop > 0) return
  held = { page, x, y, far: 0 }
}

function move(e: TouchEvent) {
  if (!held) return
  const { page, x, y } = held, { clientX, clientY } = e.touches[0]!, down = clientY - y
  // A card that was held long enough is in the hand now.
  if (drag.peek() || !e.cancelable) return back()
  if (!held.sign) {
    if (!down && clientX === x) return
    if (down <= Math.abs(clientX - x)) { held = null; return }
    page.before(held.sign = put(''))
  }
  e.preventDefault()
  const far = held.far = most * (1 - Math.exp(-Math.max(0, down) / 180)), sign = held.sign!
  page.style.translate = `0 ${far}px`
  sign.style.height = far + 'px'
  sign.style.opacity = `${Math.min(1, far / enough)}`
  const go = sign.classList.toggle('go', far >= enough)
  sign.lastChild!.textContent = go ? 'Let go to search or filter' : words
}

function end(e: TouchEvent) {
  if (!held) return
  const go = e.type === 'touchend' && held.far >= enough
  back()
  if (go) find()
}

addEventListener('touchstart', start, { passive: true })
addEventListener('touchmove', move, { passive: false })
addEventListener('touchend', end)
addEventListener('touchcancel', end)

// The hint, at the bottom of a board and of the page with all boards. It is only there while
// nothing else is: what is in its way is seen by the browser, also while lists slide, fold, or grow.
let hint: HTMLElement | undefined, eyes: IntersectionObserver | undefined
const inWay = new Set<Element>()
function look() {
  const page = document.querySelector('.held:has(> .lists, .tiles, :not(.fy) > .empty)')
  if (!page || !phone.matches) return
  hint ??= put('hint off')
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
