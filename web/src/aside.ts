// While a card, a list, or a board is dragged, the others slide aside for it, and close the gap
// that it left. drag.ts says where it would go, and only counts where the others are
// going, not where they are on the way.
import { makeRoom, place, shift, slides } from './drag'

const how = { duration: 200, easing: 'cubic-bezier(.2, 0, 0, 1)' }, far = { ...how, duration: 280 }
const calm = matchMedia('(prefers-reduced-motion: reduce)')
const growing = new WeakMap<Element, { a: Animation; from: number; to: number }>()

makeRoom.in = (box, held) => {
  if (calm.matches) return () => {}
  const cards = held?.kind === 'card'
  const was = new Map((cards ? near(box, held.h + 10) : [...box.querySelectorAll<HTMLElement>(held?.kind === 'list' ? '[data-list]' : ':scope > [data-board]')]).map((x) => [x, place(x)]))
  const height = box.offsetHeight
  return () => {
    // All are measured before the first one starts, so that the page is laid out only once.
    const now = [...was].map(([el, from]) => [el, from, place(el), shift(el)] as const)
    for (const [el, from, to, on] of now) {
      const x = from.x - to.x, y = from.y - to.y
      // What already slides to the right place goes on, and what is in the hand isn't there.
      if (Math.abs(x) + Math.abs(y) < .5 || !to.width || el.matches('.lift, .void')) continue
      slides.get(el)?.cancel()
      const a = el.animate({ translate: [`${x + on.x}px ${y + on.y}px`, '0px 0px'] }, box.matches('.tiles') ? far : how)
      slides.set(el, a)
      const end = () => { if (slides.get(el) === a) slides.delete(el) }
      a.finished.then(end, end)
    }
    if (cards) grow(box, height)
  }
}

/** The cards in view, and those that come into view when something this high comes or goes. */
function near(box: HTMLElement, extra: number) {
  // The one in the hand is still there, but out of place.
  const cards = [...box.querySelectorAll<HTMLElement>('.card:not(.lift)')], view = box.getBoundingClientRect()
  let lo = 0, hi = cards.length
  while (lo < hi) {
    const mid = (lo + hi) >> 1
    if (place(cards[mid]!).bottom < view.top - extra) lo = mid + 1
    else hi = mid
  }
  let end = lo
  while (end < cards.length && place(cards[end]!).top < view.bottom + extra) end++
  return cards.slice(lo, end)
}

/** A list gets taller or shorter along with its cards, or it would cut them off. */
function grow(box: HTMLElement, from: number) {
  const was = growing.get(box), time = was?.a.currentTime
  was?.a.cancel()
  growing.delete(box)
  const to = box.offsetHeight, on = was?.to === to
  if (on) from = was.from
  if (from === to) return
  // While it grows it looks as if it could scroll, so its edges aren't soft then.
  const a = box.animate({ height: [from + 'px', to + 'px'], maskImage: ['none', 'none'] }, how)
  if (on) a.currentTime = time!
  growing.set(box, { a, from, to })
  const end = () => { if (growing.get(box)?.a === a) growing.delete(box) }
  a.finished.then(end, end)
}
