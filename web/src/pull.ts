// On a phone, search also opens when the page is pulled down. What scrolls under the finger
// has to be at its top, so that scrolling back up never turns into it.
import { find } from './app'
import { drag } from './drag'

/** How far the page has to come down, and how far it can at most. It lags behind the finger, more and more. */
const enough = 64, most = 120
const phone = matchMedia('(max-width: 680px)'), calm = matchMedia('(prefers-reduced-motion: reduce)')
let held: { page: HTMLElement; x: number; y: number; sign?: HTMLElement; far: number } | null = null

/** The page goes back to its place, also while search opens over it. */
function back() {
  const { page, sign } = held!
  held = null
  if (!sign) return
  const time = { duration: calm.matches ? 0 : 180, easing: 'ease-out' }
  page.animate({ translate: [page.style.translate, '0 0'] }, time)
  page.style.translate = ''
  const end = () => sign.remove()
  sign.animate({ opacity: [sign.style.opacity, 0] }, { ...time, fill: 'forwards' }).finished.then(end, end)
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
    const sign = held.sign = document.createElement('div')
    sign.className = 'pull'
    sign.ariaHidden = 'true'
    sign.append(document.querySelector('.look svg')!.cloneNode(true), document.createElement('span'))
    page.before(sign)
  }
  e.preventDefault()
  const far = held.far = most * (1 - Math.exp(-Math.max(0, down) / 180)), sign = held.sign!
  page.style.translate = `0 ${far}px`
  sign.style.height = far + 'px'
  sign.style.opacity = `${Math.min(1, far / enough)}`
  sign.classList.toggle('far', far >= enough)
  sign.lastElementChild!.textContent = far < enough ? 'Pull down to search' : 'Let go to search'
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
