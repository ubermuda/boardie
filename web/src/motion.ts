// Fades things in when they appear and out when they go, and closes or opens
// the space around them. It watches the page instead of living in each
// component, so what is on screen is always right and only looks softer.
import { drag, dropped } from './drag'

const inLine = '.card, .list:not(.new), .it, .cm, .parts > section, .wrap > .row, .rows > .row, .box'
const alone = '.ft, .tile, .pop, .toast, dialog' // nothing around it has to make room
const time = 180
const ghosts = new WeakSet<Node>()
const calm = matchMedia('(prefers-reduced-motion: reduce)')
const px = (v: string) => parseFloat(v) || 0

// What leaves the page forgets how far it was scrolled.
const scrolled = new WeakMap<EventTarget, number>()

type Gone = { el: HTMLElement; next: Node | null; prev: Node | null }

function appear(el: HTMLElement, box: HTMLElement) {
  if (el.matches('dialog')) return // has its own, in the styles
  el.animate({ opacity: [0, 1] }, { duration: time, easing: 'ease-out' })
  // A box in the settings scrolls into view, which needs its full size.
  if (!el.matches(inLine) || el.matches('.box') || scrolls(box)) return
  const side = box.matches('.lists') ? 'Right' : 'Bottom'
  const s = getComputedStyle(el), now = px(s[`margin${side}`])
  const size = (side === 'Right' ? el.offsetWidth : el.offsetHeight) + px(s.marginTop) + px(getComputedStyle(box)[side === 'Right' ? 'columnGap' : 'rowGap'])
  el.animate({ [`margin${side}`]: [now - size + 'px', now + 'px'] }, { duration: time, easing: 'ease-out' })
}

function vanish({ el, next, prev }: Gone, box: HTMLElement) {
  if (el.matches('dialog')) {
    // Only its picture stays. The page can be used at once, and no dialog is open.
    const top = scrolled.get(el) ?? 0, picture = document.createElement('div')
    picture.className = el.className + ' bye'
    picture.append(...el.childNodes)
    scrolled.set(picture, top)
    el = picture
  }
  const here = (n: Node | null) => n instanceof HTMLElement && n.parentNode === box && !ghosts.has(n) ? n : null
  const after = here(next), before = here(prev), line = el.matches(inLine), flat = box.matches('.lists')
  // Goes last, so that Preact finds its own elements where it left them.
  ghosts.add(el)
  el.inert = true
  for (const x of [el, ...el.querySelectorAll('[data-card], [data-list], [id]')]) for (const a of ['data-card', 'data-list', 'id']) x.removeAttribute(a)
  const style = getComputedStyle(box), gap = px(flat ? style.columnGap : style.rowGap)
  const b = box.getBoundingClientRect(), a = after?.getBoundingClientRect(), p = before?.getBoundingClientRect()
  if (line) Object.assign(el.style, { position: 'absolute', top: '0', left: '0', margin: '0', ...(!flat && { width: b.width - px(style.paddingLeft) - px(style.paddingRight) + 'px' }) })
  box.append(el)
  if (el.matches('.toast')) el.showPopover()
  for (const x of [el, ...el.querySelectorAll('.cards')]) x.scrollTop = scrolled.get(x) ?? 0
  if (line) {
    const r = el.getBoundingClientRect()
    const x = flat && (a || p) ? a ? a.left : p!.right + gap : b.left + px(style.paddingLeft)
    const y = !flat && (a || p) ? a ? a.top : p!.bottom + gap : b.top + px(style.paddingTop)
    el.style.left = x - r.left + 'px'; el.style.top = y - r.top + 'px'
    const size = (flat ? r.width : r.height) + gap, mover = after ?? before
    if (mover && !scrolls(box)) {
      const side = `margin${after ? flat ? 'Left' : 'Top' : flat ? 'Right' : 'Bottom'}` as 'marginTop'
      const now = px(getComputedStyle(mover)[side])
      mover.animate({ [side]: [now + size + 'px', now + 'px'] }, { duration: time, easing: 'ease-out' })
    }
  }
  const end = () => el.remove()
  el.animate({ opacity: [1, 0] }, { duration: time - 40, easing: 'ease-out', fill: 'forwards' }).finished.then(end, end)
}

// A long list only fades: making room there would move what is being read.
const scrolls = (box: HTMLElement) => box.matches('.cards') && box.scrollHeight > box.clientHeight + 1

function look(all: MutationRecord[]) {
  if (calm.matches || document.hidden || drag.peek() || dropped()) return
  const boxes = new Map<HTMLElement, { came: Set<HTMLElement>; went: Map<HTMLElement, Gone>; other: boolean }>()
  for (const m of all) {
    const box = m.target as HTMLElement
    if (!box.isConnected) continue
    let c = boxes.get(box)
    if (!c) boxes.set(box, c = { came: new Set(), went: new Map(), other: false })
    for (const n of m.removedNodes) if (n instanceof HTMLElement && !ghosts.has(n) && !n.isConnected) {
      if (n.matches('.wait, .none')) c.other = true
      c.went.set(n, { el: n, next: m.nextSibling, prev: m.previousSibling })
    }
    for (const n of m.addedNodes) if (n instanceof HTMLElement && !ghosts.has(n) && n.parentNode === box && !m.removedNodes.length) c.came.add(n)
  }
  // An element that was only moved also counts as removed, once.
  const moved = new Set<Node>()
  for (const m of all) for (const n of m.removedNodes) if (n.isConnected) moved.add(n)
  for (const [box, { came, went, other }] of boxes) {
    if (other) continue
    const fits = (el: HTMLElement) => el.isConnected ? el.matches(`${inLine}, ${alone}`) : (box.matches('.parts') ? el.matches('section') : box.matches('.wrap, .rows') ? el.matches('.row, .box') : el.matches(`${inLine}, ${alone}`))
    const a = [...came].filter((el) => !moved.has(el) && fits(el)), g = [...went.values()].filter((x) => fits(x.el))
    // Many at once is a new page or a filter, not something that happened.
    if (a.length + g.length > 4 || box.matches('.wrap') && a.length + g.length < came.size + went.size) continue
    for (const x of g) vanish(x, box)
    for (const el of a) appear(el, box)
  }
}

document.addEventListener('scroll', (e) => { if (e.target instanceof Element) scrolled.set(e.target, e.target.scrollTop) }, { capture: true, passive: true })
new MutationObserver(look).observe(document.getElementById('app')!, { childList: true, subtree: true })
