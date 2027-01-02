// Fades things in when they appear and out when they go, and closes or opens
// the space around them. It watches the page instead of living in each
// component, so what is on screen is always right and only looks softer. That is why it can load later.
import { paging } from './cardmenu'
import { drag, dropped } from './drag'
import { forget, pictures, still, takeOff } from './glide'
import { slide } from './pull'
import { phone } from './theme'
import { last } from './walk'

const inLine = '.card, .list:not(.new), .it, .cm, .parts > section, .wrap > .row, .rows > .row'
const alone = '.ft, .spot, .pop, .veil, .sub, .toast, .news, dialog' // nothing around it has to make room
// What a button opens and closes. It slides out from under the button, and back.
const folds = '.box, .newb, .newi, .draft, .list.new, .preview, .also, .which'
// Buttons that make way for what they open.
const openers = '.addi, .addl, .add'
const time = 180
// What stands in a line only fades, at its full size and in its place. The
// space for it opens first, and closes last.
const calmly = { open: 160, fadeIn: 320, after: 110, fadeOut: 200, before: 130 }
const ghosts = new WeakSet<Node>()
export const calm = matchMedia('(prefers-reduced-motion: reduce)')
const px = (v: string) => parseFloat(v) || 0

// What leaves the page forgets how far it was scrolled.
const scrolled = new WeakMap<EventTarget, number>()

// When menus and windows began to open, which the styles do. That starts over once they are back on the page to close.
const began = new WeakMap<EventTarget, number>()

type Gone = { el: HTMLElement; next: Node | null; prev: Node | null }

// `was` is the height of a button in the same place.
const slideIn = (height: number, was: number) => ({ transform: [`translateY(${was - height}px)`, 'none'], clipPath: [`inset(${height - was}px 0 0)`, 'inset(0)'] })
// `y` is how far it still had to come when it closes while it opens.
const slideOut = (height: number, was: number, y: number) => ({ transform: [`translateY(${y}px)`, `translateY(${was - height}px)`], clipPath: [`inset(${was - y}px 0 0)`, `inset(${height}px 0 0)`] })

/** Stops what opens it. Gives back how far it still had to come, and how much of its space was still missing. */
function halt(el: HTMLElement, side: 'marginRight' | 'marginBottom') {
  const s = getComputedStyle(el), y = new DOMMatrix(s.transform).f, now = px(s[side])
  for (const a of el.getAnimations()) a.cancel()
  return [y, px(s[side]) - now] as const
}

// A message in the corner slides in from the edge of the window, and back out.
const aside = (el: HTMLElement) => ({ transform: [`translateX(${innerWidth - el.getBoundingClientRect().left}px)`, 'none'] })
/** The message above it makes room, or takes it back once this one is out of the window. */
function shove(el: HTMLElement, box: HTMLElement, way: 1 | -1) {
  const above = box.previousElementSibling?.querySelector(':scope > .news')
  above?.animate({ transform: [`translateY(${way * (el.offsetHeight + 10)}px)`, 'none'] }, { duration: time, delay: way < 0 ? time : 0, easing: 'ease-out', fill: 'backwards' })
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
  if (whole) list.className = 'away'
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

/** One view of the changes fades into the other, while the message gets as tall as the new one needs. */
function change(told: HTMLElement, from: HTMLElement, to: HTMLElement) {
  const around = told.parentElement!, running = told.getAnimations().find((a) => a.id === 'change')
  const top = scrolled.get(told) ?? 0
  let was = told.offsetHeight
  if (running) running.cancel()
  else { to.replaceWith(from); was = told.offsetHeight; from.replaceWith(to) }
  for (const x of around.querySelectorAll('.told[inert]')) x.remove()
  told.scrollTop = 0
  // What goes lies over the new one, scrolled as it was.
  const old = document.createElement('div')
  old.className = 'told'
  old.inert = true
  old.append(from)
  ghosts.add(old).add(from)
  Object.assign(old.style, { position: 'absolute', inset: `${told.offsetTop}px 0 0` })
  around.append(old)
  old.scrollTop = top
  const end = () => old.remove()
  old.animate({ opacity: [1, 0] }, { duration: 120, easing: 'ease-out', fill: 'forwards' }).finished.then(end, end)
  to.animate({ opacity: [0, 1] }, { duration: time, delay: 60, easing: 'ease-out', fill: 'backwards' })
  told.animate({ height: [was + 'px', told.offsetHeight + 'px'] }, { id: 'change', duration: 220, easing: 'ease-out' })
}

/** Another page of a menu slides in from the right, or `back` from the left, and pushes out the one before. The menu gets the size of the new one. */
paging.turn = (menu, { at, page: old, top }, back) => {
  menu.scrollTop = 0
  for (const x of [menu, old]) for (const y of x.querySelectorAll('[inert]:not(.unf)')) y.remove()
  for (const a of menu.getAnimations({ subtree: true })) a.cancel()
  if (calm.matches) return
  const now = menu.getBoundingClientRect(), time = { duration: 240, easing: 'ease' }
  const way = back ? -1 : 1, pad = px(getComputedStyle(menu).paddingLeft)
  // Both keep their width, so that no text is cut off on the way.
  for (const x of menu.children) x.animate({ translate: [way * at.width + 'px', '0px'], minWidth: Array(2).fill(getComputedStyle(x).width) }, time)
  // It is a menu of its own, so that the arrow keys pass it by.
  old.removeAttribute('style')
  const flex = menu.matches('.fpop') // its list scrolls inside
  old.className = flex ? 'fpop' : ''
  old.inert = true
  Object.assign(old.style, { position: 'absolute', left: pad + 'px', top: pad - top + 'px', width: at.width - 2 * pad + 'px', ...(flex && { height: at.height + 'px' }) })
  menu.style.overflow = 'clip'
  menu.append(old)
  old.animate({ translate: ['0px', -way * at.width + 'px'] }, { ...time, fill: 'forwards' })
  const box = (r: DOMRect) => ({ ...(menu.matches('.ctx') && { left: r.left + 'px', top: r.top + 'px' }), width: r.width + 'px', height: r.height + 'px' })
  menu.animate([box(at), box(now)], time).finished.then(() => { old.remove(); menu.style.overflow = '' }, () => {})
}

/** The window of the next card slides in from below, or the previous one from above, and the one before leaves at the other side. */
function step(to: HTMLElement, from: HTMLElement) {
  const dlg = to.querySelector<HTMLElement>('.dlg')!, old = from.querySelector<HTMLElement>('.dlg:not([inert])')!, body = old.querySelector('.body')
  if (!last.way || !body) return
  // The page behind is dimmed already.
  for (const a of to.getAnimations({ subtree: true })) if (/^(fade|rise)$/.test((a as CSSAnimation).animationName)) a.finish()
  const s = getComputedStyle(to), top = px(s.paddingTop), time = { duration: 280, easing: 'ease' }, at = top - (scrolled.get(from) ?? 0)
  old.inert = true
  Object.assign(old.style, { position: 'absolute', top: at + 'px', left: '0', width: dlg.offsetWidth + 'px', animation: 'none' })
  if (getComputedStyle(dlg).maxHeight !== 'none') old.style.maxHeight = to.clientHeight - top - px(s.paddingBottom) + 'px'
  // Under the new one, whose arrows are at the bottom of a phone.
  to.prepend(old)
  old.style.left = dlg.getBoundingClientRect().left - old.getBoundingClientRect().left + 'px'
  body.scrollTop = scrolled.get(body) ?? 0
  const far = last.way * Math.max(innerHeight, top + old.offsetHeight, top + dlg.offsetHeight)
  // The arrows and the × can be pressed where they will be, and nothing else until then.
  const places = [...dlg.querySelectorAll('.tt ~ .ico, .nx button')].map((el) => [el, el.getBoundingClientRect()] as const)
  const press = (e: MouseEvent) => {
    if (!e.isTrusted || !e.detail) return
    e.stopPropagation()
    places.find(([, r]) => e.clientX >= r.left && e.clientX < r.right && e.clientY >= r.top && e.clientY < r.bottom)?.[0].dispatchEvent(new MouseEvent('click', { bubbles: true, detail: 1 }))
  }
  to.addEventListener('click', press, true)
  to.animate({ overflow: ['hidden', 'hidden'] }, time)
  // Not a transform, which would take the arrows at the bottom of a phone along. What passes under the mouse isn't hovered.
  dlg.animate({ top: [far + 'px', '0px'], pointerEvents: ['none', 'none'] }, time)
  const end = () => { old.remove(); to.removeEventListener('click', press, true) }
  old.animate({ top: [at + 'px', at - far + 'px'] }, { ...time, fill: 'forwards' }).finished.then(end, end)
}

/** `was` is the height of what this takes over from. Another box fades into it. */
function appear(el: HTMLElement, box: HTMLElement, was = 0, fades = false) {
  if (el.matches('dialog, .pop, .veil, .sub')) return // these have their own, in the styles
  if (el.matches('.news')) { shove(el, box, 1); return void el.animate(aside(el), { duration: 240, easing: 'ease-out' }) }
  const fold = el.matches(folds), plain = el.matches(inLine), makesRoom = !scrolls(box)
  if (plain) {
    // A card that was never on screen only has a guessed height, and would jump.
    const own = () => { if (el.matches('.card')) el.style.contentVisibility = '' }
    if (el.matches('.card')) el.style.contentVisibility = 'visible'
    el.animate({ opacity: [0, 1] }, { duration: calmly.fadeIn, delay: makesRoom ? calmly.after : 0, easing: 'ease-out', fill: 'backwards' }).finished.then(own, own)
  }
  else el.animate(fold && !fades && makesRoom ? slideIn(el.offsetHeight, was) : { opacity: [0, 1] }, { duration: time, easing: 'ease-out' })
  if (!plain && !fold || !makesRoom || el.matches('.list.new')) return
  const side = box.matches('.lists') ? 'Right' : 'Bottom'
  const s = getComputedStyle(el), now = px(s[`margin${side}`])
  const size = was && !el.matches('.draft') ? el.offsetHeight : (side === 'Right' ? el.offsetWidth : el.offsetHeight) + px(s.marginTop) + px(getComputedStyle(box)[side === 'Right' ? 'columnGap' : 'rowGap'])
  el.animate({ [`margin${side}`]: [(fold && !was ? 0 : now) - size + was + 'px', now + 'px'] }, { duration: plain ? calmly.open : time, easing: 'ease-out' })
  // A row of a grid can't be less than nothing, so the gap has to come off what is below.
  const next = el.nextElementSibling, gap = px(getComputedStyle(box).rowGap)
  if (getComputedStyle(box).display === 'grid' && !was && gap && next) { const m = px(getComputedStyle(next).marginTop); next.animate({ marginTop: [m - gap + 'px', m + 'px'] }, { duration: plain ? calmly.open : time, easing: 'ease-out' }) }
}

/** `heir` is a box or a button that takes its place. Gives back its height. */
function vanish({ el, next, prev }: Gone, box: HTMLElement, heir?: HTMLElement): number | void {
  if (el.matches('dialog')) {
    // Only its picture stays. The page can be used at once, and no dialog is open.
    const top = scrolled.get(el) ?? 0, picture = document.createElement('div')
    picture.className = el.className + ' bye'
    picture.append(...el.childNodes)
    scrolled.set(picture, top)
    began.set(picture, began.get(el) ?? 0)
    el = picture
  }
  const here = (n: Node | null) => n instanceof HTMLElement && n.parentNode === box && !ghosts.has(n) ? n : null
  const after = heir ?? here(next), before = here(prev), flat = box.matches('.lists')
  // Outside the page it no longer has the parent that some of the selectors ask for.
  const fold = el.matches(folds), line = fold || el.matches(inLine) || !el.matches(alone) && el.matches(inside(box)), plain = line && !fold
  const under = heir?.matches(openers) ? heir.offsetHeight : 0
  // Goes last, so that Preact finds its own elements where it left them.
  ghosts.add(el)
  el.inert = true
  for (const x of [el, ...el.querySelectorAll('[data-card], [data-list], [id]')]) for (const a of ['data-card', 'data-list', 'id']) x.removeAttribute(a)
  const style = getComputedStyle(box), gap = px(flat ? style.columnGap : style.rowGap)
  const b = box.getBoundingClientRect(), a = after?.getBoundingClientRect(), p = before?.getBoundingClientRect()
  if (line) Object.assign(el.style, { position: 'absolute', top: '0', left: '0', margin: '0', ...(!flat && { width: b.width - px(style.paddingLeft) - px(style.paddingRight) + 'px' }) })
  // The next board has already moved up to where this one was, so it fades on top of that.
  const over = el.matches('.spot') && a
  if (over) Object.assign(el.style, { position: 'absolute', top: '0', left: '0', width: a.width + 'px', height: a.height + 'px' })
  box.append(el)
  if (over) { const r = el.getBoundingClientRect(); el.style.left = a.left - r.left + 'px'; el.style.top = a.top - r.top + 'px' }
  if (el.matches('.toast')) el.showPopover()
  for (const x of [el, ...el.querySelectorAll('.cards, .body, .found')]) x.scrollTop = scrolled.get(x) ?? 0
  // It stops how far it was, and goes back from there.
  for (const a of el.getAnimations({ subtree: true })) if (/^(menu|fade|rise)$/.test((a as CSSAnimation).animationName)) {
    a.currentTime = performance.now() - (began.get((a.effect as KeyframeEffect).target!) ?? 0)
    a.pause()
  }
  const shown = getComputedStyle(el).opacity
  let still = 0
  if (line) {
    el.style.margin = ''
    const [far, missing] = halt(el, flat ? 'marginRight' : 'marginBottom')
    still = far
    const m = getComputedStyle(el), top = fold && !under ? px(m.marginTop) : 0, own = fold ? top + px(m.marginBottom) : 0
    el.style.margin = '0'
    const r = el.getBoundingClientRect()
    const x = flat && (a || p) ? a ? a.left : p!.right + gap : b.left + px(style.paddingLeft)
    const y = !flat && (a || p) ? a ? a.top : p!.bottom + gap : b.top + px(style.paddingTop)
    el.style.left = x - r.left + 'px'; el.style.top = y - r.top + top + 'px'
    const size = (under ? r.height - under : (flat ? r.width : r.height) + gap + own) - missing, mover = after ?? before
    if (mover && (!heir || under && !flat) && !scrolls(box)) {
      const side = `margin${under ? 'Bottom' : after ? flat ? 'Left' : 'Top' : flat ? 'Right' : 'Bottom'}` as 'marginTop'
      const now = px(getComputedStyle(mover)[side])
      // Part of the margin can disappear in the one above it. It stops there, so that it moves as long as the form.
      let lost = 0
      if (fold && side === 'marginTop') {
        mover.style.marginTop = now + size + 'px'
        // From the top of the box, because a message in the corner grows upwards.
        lost = Math.max(0, a!.top - b.top + size - (mover.getBoundingClientRect().top - box.getBoundingClientRect().top))
        mover.style.marginTop = ''
      }
      mover.animate({ [side]: [now + size + lost + 'px', now + lost + 'px'] }, { duration: plain ? calmly.open : time, delay: plain ? calmly.before : 0, easing: 'ease-out', fill: 'backwards' })
      // Without what left, there may have been less to scroll for a moment.
      const scroller = box.closest('.told, .body')
      if (scroller) scroller.scrollTop = scrolled.get(scroller) ?? scroller.scrollTop
    }
  }
  const end = () => el.remove()
  if (phone.matches && el.matches('.find:not(.off)')) return slide(el, 0, end)
  if (el.matches('.news')) { shove(el, box, -1); return void el.animate(aside(el), { duration: time, easing: 'ease-out', direction: 'reverse', fill: 'forwards' }).finished.then(end, end) }
  if (el.matches('.pop, .veil, .sub')) {
    const menus = el.matches('.pop') ? [el] : [...el.querySelectorAll<HTMLElement>('.pop')]
    for (const x of menus) x.animate({ opacity: 0, translate: x.style.getPropertyValue('--from') || '0 -8px' }, { duration: 120, easing: 'ease-in', fill: 'forwards' }).finished.then(end, end)
    return
  }
  const slides = fold && (!heir || !!under), height = el.offsetHeight
  el.animate(slides ? slideOut(height, under, still) : { opacity: [shown, 0] }, { duration: plain ? calmly.fadeOut : slides ? time : time - 40, easing: 'ease-out', fill: 'forwards' }).finished.then(end, end)
  return height
}

/** The form for a new card. The button that takes its place is below the cards, outside of them. */
function closeDraft(form: HTMLElement, cards: HTMLElement, button: HTMLElement) {
  const list = cards.parentElement!, row = list.parentElement!
  ghosts.add(form)
  form.inert = true
  list.append(form)
  const [y, missing] = halt(form, 'marginBottom')
  Object.assign(form.style, { position: 'absolute', left: '10px', top: button.offsetTop + 'px', width: cards.clientWidth - 20 + 'px' })
  const height = form.offsetHeight, was = button.offsetHeight, more = height - was - missing
  const end = () => form.remove(), r = getComputedStyle(row)
  // A list that fills the window doesn't get smaller.
  if (scrolls(cards) || list.offsetHeight + more > row.clientHeight - px(r.paddingTop) - px(r.paddingBottom)) return end()
  form.animate(slideOut(height, was, y), { duration: time, easing: 'ease-out', fill: 'forwards' }).finished.then(end, end)
  const now = px(getComputedStyle(button).marginBottom)
  button.animate({ marginBottom: [now + more + 'px', now + 'px'] }, { duration: time, easing: 'ease-out' })
}

/** How much room a button took that isn't in the page any more. */
function room(button: HTMLElement, box: HTMLElement) {
  ghosts.add(button)
  box.append(button)
  const size = button.offsetHeight + (button.matches('.add') ? px(getComputedStyle(button).marginBottom) : 0)
  button.remove()
  return size
}

// A long list only fades: making room there would move what is being read.
const scrolls = (box: HTMLElement) => box.matches('.cards') && box.scrollHeight > box.clientHeight + 1

/** What counts as a thing of its own in here. */
const inside = (box: HTMLElement) => box.matches('.parts') ? 'section' : box.matches('.wrap, .rows') ? `.row, ${folds}` : `${inLine}, ${alone}, ${folds}`

function look(all: MutationRecord[]) {
  if (calm.matches || document.hidden || drag.peek() || dropped()) return forget()
  if (still.on) {
    // On a phone, search leaves while the cards it filters come and go.
    if (phone.matches) for (const m of all) for (const n of m.removedNodes) if (n instanceof HTMLElement && n.matches('dialog.find:not(.off)') && !n.isConnected) vanish({ el: n, next: null, prev: null }, m.target as HTMLElement)
    return forget()
  }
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
      const opened = [...came].find((el) => el.matches('.away')), closed = [...went.keys()].find((el) => el.matches('.away'))
      if (opened) for (const x of box.querySelectorAll('.away[inert]')) x.remove()
      if (closed && !opened) { ghosts.add(closed); closed.inert = true; box.append(closed); const told = closed.querySelector('.told')!; told.scrollTop = scrolled.get(told) ?? 0 }
      const list = opened ?? closed
      if (list) unroll(box, list, [list], !opened)
      continue
    }
    if (box.matches('.told')) {
      const [to] = came, [from] = went.keys()
      if (to && from) change(box, from, to)
      continue
    }
    const fits = (el: HTMLElement) => el.isConnected ? el.matches(`${inLine}, ${alone}, ${folds}`) : el.matches(inside(box))
    const a = [...came].filter((el) => !moved.has(el) && fits(el)), g = [...went.values()].filter((x) => fits(x.el))
    // Many at once is a new page or a filter, not something that happened.
    if (a.length + g.length > 4 || box.matches('.wrap') && a.length + g.length < came.size + went.size) continue
    // A comment that was being written is there: it just takes the place of its sign.
    const sign = g.findIndex((x) => x.el.matches('.now')), said = a.findIndex((el) => el.matches('.cm:not(.now)'))
    if (sign >= 0 && said >= 0) { g.splice(sign, 1); a.splice(said, 1) }
    // The next card is in the same window.
    const now = a.find((el) => el.matches('.over')), i = g.findIndex((x) => x.el.matches('.over'))
    if (now && i >= 0) step(now, g.splice(i, 1)[0]!.el)
    // The form for a new card is with the cards, and its button is below them.
    const below = box.matches('.cards') ? boxes.get(box.parentElement!) : undefined
    const opener = [...(below ?? { went }).went.keys()].find((el) => el.matches(openers)), closer = [...(below ?? { came }).came].find((el) => el.matches(openers))
    const heir = a.find((el) => el.matches('.box')), was = new Map<HTMLElement, number>()
    for (const x of g) {
      const next = !x.el.matches(folds) ? undefined : x.el.matches('.box') ? heir : closer
      if (x.el.matches('.draft')) { if (next) closeDraft(x.el, box, next); continue }
      // The new list is where the form was.
      if (x.el.matches('.list.new') && a.length) continue
      const h = vanish(x, box, next)
      if (next && next === heir && h) was.set(next, h)
    }
    for (const el of a) appear(el, box, was.get(el) ?? (opener && el.matches(folds) ? room(opener, below ? box.parentElement! : box) : 0), was.has(el))
  }
}

document.addEventListener('animationstart', (e) => began.set(e.target!, performance.now()), true)
document.addEventListener('scroll', (e) => { if (e.target instanceof Element) scrolled.set(e.target, e.target.scrollTop) }, { capture: true, passive: true })
new MutationObserver(look).observe(document.getElementById('app')!, { childList: true, subtree: true })
