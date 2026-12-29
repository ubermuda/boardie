// How the lists of a board change place, size and name, whoever changes them.
// These parts look at the page right before and right after Preact changes it.
import { Component, type ComponentChildren, type HTMLAttributes } from 'preact'
import { Bar } from './bar'
import { drag, dropped, loosen, makeRoom, place, settle, slides } from './drag'

const time = 380, fold = 260 // the same as for a card that moves
const calm = matchMedia('(prefers-reduced-motion: reduce)')
const still = () => calm.matches || document.hidden || !!drag.peek() || dropped()

const columns = (row: Element) => [...row.children].filter((x): x is HTMLElement => x.matches('.list:not(.new, [inert])'))

interface Place { id: string; position: string }
interface Before { back: () => void; at: Map<HTMLElement, number> | null }

/** The lists next to each other. A list that moves glides, and the others make room. */
export class Row extends Component<{ lists: Place[]; /** Where the list in the hand would go. */ hole: number; children: ComponentChildren }> {
  row: HTMLElement | null = null

  override getSnapshotBeforeUpdate(old: { lists: Place[]; hole: number }): Before | (() => void) | null {
    const held = drag.peek()
    if (held && old.hole !== this.props.hole) return makeRoom.in?.(this.row!, held) ?? null
    const now = this.props.lists, was = old.lists
    if (now === was || now.length === was.length && now.every((l, i) => l.id === was[i]!.id)) return null
    const same = now.length === was.length && now.every((l) => was.some((o) => o.id === l.id))
    return { back: keep(this.row!), at: same && !still() ? new Map(columns(this.row!).map((x) => [x, x.getBoundingClientRect().left])) : null }
  }

  override componentDidUpdate(old: { lists: Place[] }, _: unknown, before: Before | (() => void) | null) {
    if (!before) return
    if (typeof before === 'function') return before()
    before.back()
    if (!before.at) return
    const moved = new Set(this.props.lists.filter((l) => old.lists.find((o) => o.id === l.id)?.position !== l.position).map((l) => l.id))
    if (moved.size > 4) return
    for (const x of before.at.keys()) slides.get(x)?.cancel()
    const ends = new Map([...before.at.keys()].map((x) => [x, x.getBoundingClientRect()]))
    for (const [x, from] of before.at) {
      const end = ends.get(x)!, off = (left: number) => left + end.width < 0 || left > innerWidth
      if (Math.abs(from - end.left) < 1 || off(from) && off(end.left)) continue
      // One that comes from far out of view starts at the edge.
      const by = Math.max(-end.width, Math.min(from, innerWidth)) - end.left, top = moved.has(x.dataset.list!)
      const shadow = '0 0 0 0 #0000'
      const a = x.animate({ translate: [by + 'px', '0px'], ...(top && { boxShadow: [shadow, '0 10px 26px #00000040', '0 10px 26px #00000040', shadow] }) }, { duration: time, easing: 'cubic-bezier(.65, 0, .35, 1)' })
      slides.set(x, a)
      x.classList.toggle('going', top)
      const end_ = () => { if (slides.get(x) === a) { slides.delete(x); x.classList.remove('going') } }
      a.finished.then(end_, end_)
    }
  }

  override render() { return <div class="held"><main class="lists" ref={(el) => { this.row = el }}>{this.props.children}</main><Bar flat /></div> }
}

/**
 * Taking an element out of the page and putting it back elsewhere makes it
 * forget the cursor and how far it was scrolled. Newer browsers can move it
 * without that. For the others, this puts both back.
 */
function keep(row: HTMLElement): () => void {
  if ('moveBefore' in Element.prototype) return () => {}
  const el = document.activeElement instanceof HTMLElement && row.contains(document.activeElement) ? document.activeElement : null
  const field = el instanceof HTMLInputElement || el instanceof HTMLTextAreaElement ? el : null
  let at: [number | null, number | null] = [null, null]
  try { if (field) at = [field.selectionStart, field.selectionEnd] } catch { /* a number field has none */ }
  const scrolled = [...row.querySelectorAll('.cards')].map((x) => [x, x.scrollTop] as const).filter(([, top]) => top)
  // It isn't really left, so nothing should be saved or closed.
  const hush = (e: Event) => e.stopImmediatePropagation(), kinds = ['blur', 'focusout', 'change'] as const
  for (const k of kinds) addEventListener(k, hush, true)
  return () => {
    for (const [x, top] of scrolled) if (x.scrollTop !== top) x.scrollTop = top
    if (el?.isConnected && document.activeElement !== el) {
      el.focus({ preventScroll: true })
      try { if (field && at[0] !== null) field.setSelectionRange(at[0], at[1]) } catch { /* as above */ }
    }
    for (const k of kinds) removeEventListener(k, hush, true)
  }
}

/** A card, where it was, and the ones before and after it. */
type Seen = [Element, number, Element | null, Element | null]

/**
 * The cards of a list. What somebody is reading stays where it is when a card
 * above it comes, goes, or moves. Browsers have scroll anchoring for that, but
 * Safari's often misses, so it is off until this is done.
 */
export class Cards extends Component<{ /** Where the card in the hand would go. */ hole: number; children: ComponentChildren }> {
  box: HTMLElement | null = null
  frame = 0
  /** Cards drawn for a moment to know their height. */
  drawn: HTMLElement[] = []
  hold: (() => void) | null = null

  override getSnapshotBeforeUpdate(old: { hole: number }): { from: number; seen: Seen[] } | (() => void) | null {
    const box = this.box!, held = drag.peek()
    if (held) return old.hole !== this.props.hole && makeRoom.in?.(box, held) || null
    // The answer of the server may come right after something above got its height.
    this.hold?.()
    const from = box.scrollTop
    if (!from) return null
    const top = box.getBoundingClientRect().top, seen: Seen[] = []
    // Less than 8 px of a card doesn't count as in view, the same as in glide.ts.
    for (const x of box.children) {
      const r = place(x)
      if (r.bottom > top + 8) seen.push([x, r.top, x.previousElementSibling, x.nextElementSibling])
      if (seen.length === 3) break // the first may be the one that goes, or moves
    }
    box.style.overflowAnchor = 'none'
    return { from, seen }
  }

  override componentDidUpdate(_: unknown, __: unknown, was: { from: number; seen: Seen[] } | (() => void) | null) {
    if (!was) return
    if (typeof was === 'function') return was()
    const box = this.box!, here = was.seen.filter(([x]) => x.parentNode === box)
    // A card that moved within the list has other neighbors on both sides. The others keep at least one.
    const kept = here.find(([x, , prev, next]) => x.previousElementSibling === prev || x.nextElementSibling === next) ?? here[0]
    let at = box.scrollTop
    const hold = this.hold = () => {
      // Somebody scrolls or drags, or the form for a new card did. A browser may round what was set.
      if (!kept || !(Math.abs(box.scrollTop - at) <= 1) || drag.peek()) return
      box.scrollTop += place(kept[0]).top - kept[1]
      at = box.scrollTop
    }
    if (at <= was.from) hold()
    else at = NaN
    // A card only has a guessed height until it is drawn. The ones that come into view above it are drawn now,
    // or they would push it away a moment later.
    const top = box.getBoundingClientRect().top
    for (let x = kept?.[0].previousElementSibling; x instanceof HTMLElement && place(x).bottom > top; x = x.previousElementSibling) {
      if (x.style.contentVisibility) continue
      x.style.contentVisibility = 'visible'
      this.drawn.push(x)
      hold()
    }
    cancelAnimationFrame(this.frame)
    // The ones out of view get their height some frames later.
    const step = (left: number) => {
      hold()
      if (left === 10) for (const x of this.drawn.splice(0)) x.style.contentVisibility = ''
      if (left) this.frame = requestAnimationFrame(() => step(left - 1))
      else { box.style.overflowAnchor = ''; this.hold = null }
    }
    this.frame = requestAnimationFrame(() => step(12))
  }

  override render() { return <div class="cards" ref={(el) => { this.box = el }}>{this.props.children}</div> }
}

/** The board scrolls along with a list that opens, only as far as it takes to show all of it. On a phone, `settle` does that. */
function follow(el: HTMLElement, wide: number, opening?: Animation) {
  if (matchMedia('(max-width: 680px)').matches) return
  const row = el.parentElement!, box = row.getBoundingClientRect(), { left } = el.getBoundingClientRect(), pad = getComputedStyle(row)
  const from = row.scrollLeft, by = Math.min(left - box.left - parseFloat(pad.paddingLeft), Math.max(0, left + wide - box.right + parseFloat(pad.paddingRight)))
  let at = from
  const step = () => {
    // Somebody scrolls, or closes it again.
    if (row.scrollLeft !== at || opening?.playState === 'idle') return
    const part = opening?.effect!.getComputedTiming().progress ?? 1
    row.scrollLeft = from + by * part
    at = row.scrollLeft
    if (part < 1) requestAnimationFrame(step)
  }
  if (by) step()
}

interface Size { w: number; h: number; old: HTMLElement[]; top: number }

/** One list. It folds and unfolds, with what is in it at its own width all the time. */
export class Panel extends Component<{ shut: boolean } & HTMLAttributes<HTMLElement> & Record<`data-${string}`, string | undefined>> {
  el: HTMLElement | null = null
  folding: Animation | null = null

  override getSnapshotBeforeUpdate(old: { shut: boolean }): Size | null {
    const el = this.el
    if (old.shut === this.props.shut || !el) return null
    // Before anything changes, or the board already jumps.
    if (!drag.peek()) loosen()
    if (still()) return null
    const r = el.getBoundingClientRect()
    if (r.right < 0 || r.left > innerWidth) return null
    return { w: el.offsetWidth, h: el.offsetHeight, old: this.props.shut ? [...el.querySelectorAll<HTMLElement>(':scope > .lh, :scope > .cards')] : [], top: el.querySelector('.cards')?.scrollTop ?? 0 }
  }

  override componentDidUpdate(old: { shut: boolean }, __: unknown, was: Size | null) {
    const el = this.el, id = this.props['data-list']
    if (id && old.shut !== this.props.shut && !drag.peek()) settle(id, fold + 20)
    if (el && old.shut && !this.props.shut && calm.matches) follow(el, el.offsetWidth)
    if (!was || !el) return
    this.folding?.cancel()
    el.querySelector(':scope > .leaving')?.remove()
    // A card that was not on screen only has a guessed height.
    const cards = [...el.querySelectorAll<HTMLElement>('.card')].slice(0, 30)
    for (const c of cards) c.style.contentVisibility = 'visible'
    const w = el.offsetWidth, h = el.offsetHeight
    el.style.setProperty('--w', w + 'px')
    el.classList.add('folding')
    const a = this.folding = el.animate({ width: [was.w + 'px', w + 'px'], height: [was.h + 'px', h + 'px'] }, { duration: fold, easing: 'ease-in-out' })
    if (old.shut) follow(el, w, a)
    for (const x of el.children) x.animate({ opacity: [0, 1] }, { duration: fold, easing: 'ease-out' })
    let past: HTMLElement | null = null
    if (was.old.length) {
      // What was in it fades out where it was. Only a picture of it stays.
      past = document.createElement('div')
      past.className = 'leaving'
      past.inert = true
      past.setAttribute('aria-hidden', 'true')
      past.style.cssText = `width:${was.w}px;height:${was.h}px`
      past.append(...was.old)
      for (const x of past.querySelectorAll('[data-card], [id]')) { x.removeAttribute('data-card'); x.removeAttribute('id') }
      el.append(past)
      past.querySelector('.cards')!.scrollTop = was.top
      past.animate({ opacity: [1, 0] }, { duration: fold - 60, easing: 'ease-out', fill: 'forwards' })
    }
    const end = () => { past?.remove(); for (const c of cards) c.style.contentVisibility = ''; if (this.folding === a) { this.folding = null; el.classList.remove('folding'); el.style.removeProperty('--w') } }
    a.finished.then(end, end)
  }

  override render() {
    const { shut, children, ...rest } = this.props
    return <section {...rest} class={'list' + (shut ? ' shut' : '')} ref={(el: HTMLElement | null) => { this.el = el }}>{children}</section>
  }
}

/** The name of a list. A new one fades in while its label grows or shrinks to fit. */
export class Name extends Component<{ text: string }> {
  el: HTMLElement | null = null
  override getSnapshotBeforeUpdate(old: { text: string }): number | null { return old.text !== this.props.text && this.el && !still() ? this.el.parentElement!.offsetWidth : null }
  override componentDidUpdate(_: unknown, __: unknown, was: number | null) {
    if (was === null) return
    const label = this.el!.parentElement!, now = label.offsetWidth
    if (now !== was) label.animate({ width: [was + 'px', now + 'px'] }, { duration: fold, easing: 'ease-in-out' })
    this.el!.animate({ opacity: [0, 1] }, { duration: 320, easing: 'ease-out' })
  }
  override render() { return <span ref={(el) => { this.el = el }}>{this.props.text}</span> }
}
