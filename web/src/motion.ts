// Fades things in when they appear and out when they go, and closes or opens
// the space around them. It watches the page instead of living in each
// component, so what is on screen is always right and only looks softer.
import { drag, dropped } from './drag'
import { forget, pictures, takeOff } from './glide'

const inLine = '.card, .list:not(.new), .it, .cm, .parts > section, .wrap > .row, .rows > .row, .box'
const alone = '.ft, .tile, .pop, .toast, .news, dialog' // nothing around it has to make room
const time = 180
// What stands in a line only fades, at its full size and in its place. The
// space for it opens first, and closes last.
const calmly = { open: 160, fadeIn: 320, after: 110, fadeOut: 200, before: 130 }
const ghosts = new WeakSet<Node>()
const calm = matchMedia('(prefers-reduced-motion: reduce)')
const px = (v: string) => parseFloat(v) || 0

// What leaves the page forgets how far it was scrolled.
const scrolled = new WeakMap<EventTarget, number>()

type Gone = { el: HTMLElement; next: Node | null; prev: Node | null }

// A box in the settings slides out from under its button, and back.
const slide = (height: number) => ({ transform: [`translateY(${-height}px)`, 'none'], clipPath: [`inset(${height}px 0 0)`, 'inset(0)'] })

// A message in the corner slides in from the edge of the window, and back out.
const aside = (el: HTMLElement) => ({ transform: [`translateX(${innerWidth - el.getBoundingClientRect().left}px)`, 'none'] })
/** The message above it makes room, or takes it back. */
function shove(el: HTMLElement, box: HTMLElement, way: 1 | -1) {
  const above = box.previousElementSibling?.querySelector(':scope > .news')
  above?.animate({ transform: [`translateY(${way * (el.offsetHeight + 10)}px)`, 'none'] }, { duration: time, easing: 'ease-out' })
}

/** The list in a message slides open and closed from behind the line under it. `less` are the parts that come or go. */
function unroll(news: HTMLElement, list: HTMLElement, less: HTMLElement[], close: boolean) {
  const size = () => ({ width: news.offsetWidth + 'px', height: news.offsetHeight + 'px' })
  const large = size(), wide = list.offsetWidth + 'px'
  // Without its class, the list doesn't make the message wide.
  const whole = less.includes(list)
  if (whole) list.className = ''
  for (const x of less) x.style.display = 'none'
  const small = size()
  if (whole) list.className = 'told'
  for (const x of less) x.style.display = ''
  // The text keeps its lines while the message gets wider.
  Object.assign(news.style, { overflow: 'clip', alignContent: 'end' })
  list.style.flexBasis = wide
  const [from, to] = close ? [large, small] : [small, large]
  const end = () => {
    if (close) list.remove()
    else list.style.flexBasis = ''
    if (!news.getAnimations().some((a) => a.id === 'unroll' && a.playState === 'running')) Object.assign(news.style, { overflow: '', alignContent: '' })
  }
  for (const a of news.getAnimations()) if (a.id === 'unroll') a.cancel()
  news.animate({ width: [from.width, to.width], height: [from.height, to.height] }, { id: 'unroll', duration: 220, easing: 'ease-out' }).finished.then(end, end)
}

/** `was` is the height of a box this one takes over from. */
function appear(el: HTMLElement, box: HTMLElement, was = 0) {
  if (el.matches('dialog')) return // has its own, in the styles
  if (el.matches('.news')) { shove(el, box, 1); return void el.animate(aside(el), { duration: 240, easing: 'ease-out' }) }
  const plain = el.matches(inLine) && !el.matches('.box'), makesRoom = !scrolls(box)
  if (plain) {
    // A card that was never on screen only has a guessed height, and would jump.
    const own = () => { if (el.matches('.card')) el.style.contentVisibility = '' }
    if (el.matches('.card')) el.style.contentVisibility = 'visible'
    el.animate({ opacity: [0, 1] }, { duration: calmly.fadeIn, delay: makesRoom ? calmly.after : 0, easing: 'ease-out', fill: 'backwards' }).finished.then(own, own)
  }
  else el.animate(el.matches('.box') && !was ? slide(el.offsetHeight) : { opacity: [0, 1] }, { duration: time, easing: 'ease-out' })
  if (!el.matches(inLine) || scrolls(box)) return
  const side = box.matches('.lists') ? 'Right' : 'Bottom'
  const s = getComputedStyle(el), now = px(s[`margin${side}`])
  const size = was ? el.offsetHeight : (side === 'Right' ? el.offsetWidth : el.offsetHeight) + px(s.marginTop) + px(getComputedStyle(box)[side === 'Right' ? 'columnGap' : 'rowGap'])
  el.animate({ [`margin${side}`]: [(el.matches('.box') && !was ? 0 : now) - size + was + 'px', now + 'px'] }, { duration: plain ? calmly.open : time, easing: 'ease-out' })
  // A row of a grid can't be less than nothing, so the gap has to come off what is below.
  const next = el.nextElementSibling, gap = px(getComputedStyle(box).rowGap)
  if (getComputedStyle(box).display === 'grid' && !was && gap && next) { const m = px(getComputedStyle(next).marginTop); next.animate({ marginTop: [m - gap + 'px', m + 'px'] }, { duration: plain ? calmly.open : time, easing: 'ease-out' }) }
}

/** `heir` is a box that takes its place. Gives back its height. */
function vanish({ el, next, prev }: Gone, box: HTMLElement, heir?: HTMLElement): number | void {
  if (el.matches('dialog')) {
    // Only its picture stays. The page can be used at once, and no dialog is open.
    const top = scrolled.get(el) ?? 0, picture = document.createElement('div')
    picture.className = el.className + ' bye'
    picture.append(...el.childNodes)
    scrolled.set(picture, top)
    el = picture
  }
  const here = (n: Node | null) => n instanceof HTMLElement && n.parentNode === box && !ghosts.has(n) ? n : null
  const after = heir ?? here(next), before = here(prev), flat = box.matches('.lists')
  // Outside the page it no longer has the parent that some of the selectors ask for.
  const line = el.matches(inLine) || !el.matches(alone) && el.matches(inside(box)), plain = line && !el.matches('.box')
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
    el.style.margin = ''
    const own = el.matches('.box') ? px(getComputedStyle(el).marginBottom) : 0
    el.style.margin = '0'
    const size = (flat ? r.width : r.height) + gap + own, mover = after ?? before
    if (mover && !heir && !scrolls(box)) {
      const side = `margin${after ? flat ? 'Left' : 'Top' : flat ? 'Right' : 'Bottom'}` as 'marginTop'
      const now = px(getComputedStyle(mover)[side])
      mover.animate({ [side]: [now + size + 'px', now + 'px'] }, { duration: plain ? calmly.open : time, delay: plain ? calmly.before : 0, easing: 'ease-out', fill: 'backwards' })
    }
  }
  const end = () => el.remove()
  if (el.matches('.news')) { shove(el, box, -1); return void el.animate(aside(el), { duration: time, easing: 'ease-out', direction: 'reverse', fill: 'forwards' }).finished.then(end, end) }
  const slides = el.matches('.box') && !heir, height = el.offsetHeight
  el.animate(slides ? slide(height) : { opacity: [1, 0] }, { duration: plain ? calmly.fadeOut : slides ? time : time - 40, easing: slides ? 'ease-in' : 'ease-out', direction: slides ? 'reverse' : 'normal', fill: 'forwards' }).finished.then(end, end)
  return height
}

// A long list only fades: making room there would move what is being read.
const scrolls = (box: HTMLElement) => box.matches('.cards') && box.scrollHeight > box.clientHeight + 1

/** What counts as a thing of its own in here. */
const inside = (box: HTMLElement) => box.matches('.parts') ? 'section' : box.matches('.wrap, .rows') ? '.row, .box' : `${inLine}, ${alone}`

function look(all: MutationRecord[]) {
  if (calm.matches || document.hidden || drag.peek() || dropped()) return forget()
  const glides = takeOff()
  const boxes = new Map<HTMLElement, { came: Set<HTMLElement>; went: Map<HTMLElement, Gone>; other: boolean }>()
  for (const m of all) {
    const box = m.target as HTMLElement
    if (!box.isConnected) continue
    let c = boxes.get(box)
    if (!c) boxes.set(box, c = { came: new Set(), went: new Map(), other: false })
    for (const n of m.removedNodes) if (n instanceof HTMLElement && !ghosts.has(n) && !pictures.has(n) && !glides.has(n) && !n.isConnected) {
      if (n.matches('.wait, .none')) c.other = true
      c.went.set(n, { el: n, next: m.nextSibling, prev: m.previousSibling })
    }
    for (const n of m.addedNodes) if (n instanceof HTMLElement && !ghosts.has(n) && !pictures.has(n) && !glides.has(n) && n.parentNode === box && !m.removedNodes.length) c.came.add(n)
  }
  // An element that was only moved also counts as removed, once.
  const moved = new Set<Node>()
  for (const m of all) for (const n of m.removedNodes) if (n.isConnected) moved.add(n)
  for (const [box, { came, went, other }] of boxes) {
    if (other) continue
    if (box.matches('.recap')) {
      const opened = [...came].find((el) => el.matches('.told')), closed = [...went.keys()].find((el) => el.matches('.told'))
      if (opened) for (const x of box.querySelectorAll('.told[inert]')) x.remove()
      if (closed && !opened) { ghosts.add(closed); closed.inert = true; box.append(closed); closed.scrollTop = scrolled.get(closed) ?? 0 }
      const list = opened ?? closed
      if (list) unroll(box, list, [list], !opened)
      continue
    }
    if (box.matches('.told')) { if (came.size && box.parentElement) unroll(box.parentElement, box, [...came], false); continue }
    const fits = (el: HTMLElement) => el.isConnected ? el.matches(`${inLine}, ${alone}`) : el.matches(inside(box))
    const a = [...came].filter((el) => !moved.has(el) && fits(el)), g = [...went.values()].filter((x) => fits(x.el))
    // Many at once is a new page or a filter, not something that happened.
    if (a.length + g.length > 4 || box.matches('.wrap') && a.length + g.length < came.size + went.size) continue
    const heir = a.find((el) => el.matches('.box')), was = new Map<HTMLElement, number>()
    for (const x of g) { const next = x.el.matches('.box') ? heir : undefined, h = vanish(x, box, next); if (next && h) was.set(next, h) }
    for (const el of a) appear(el, box, was.get(el))
  }
}

document.addEventListener('scroll', (e) => { if (e.target instanceof Element) scrolled.set(e.target, e.target.scrollTop) }, { capture: true, passive: true })
new MutationObserver(look).observe(document.getElementById('app')!, { childList: true, subtree: true })
