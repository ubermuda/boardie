// What opens the menu of a card, and what every menu shares. What is in the menus of a board
// loads later, see menus.tsx.
import { signal } from '@preact/signals'
import type { ComponentChildren, RefObject } from 'preact'
import { useLayoutEffect, useRef } from 'preact/hooks'
import { holding } from './drag'

export const cardMenu = signal<{ id: string; x: number; y: number; keys: boolean; finger?: boolean } | null>(null)

/** From the keyboard there is no pointer, so the menu opens at the card. */
export function menuAt(card: HTMLElement) {
  const r = card.getBoundingClientRect()
  cardMenu.value = { id: card.dataset.card!, x: r.left + 16, y: r.top + Math.min(r.height, 44), keys: true }
}

export function cardContext(e: MouseEvent) {
  if (holding()) return
  e.preventDefault()
  const card = e.currentTarget as HTMLElement
  if (e.button || e.ctrlKey) cardMenu.value = { id: card.dataset.card!, x: e.clientX, y: e.clientY, keys: false }
  else menuAt(card)
}

/** For a finger that held a card and let go. */
export const held = (card: HTMLElement, x: number, y: number) => { cardMenu.value = { id: card.dataset.card!, x, y, keys: false, finger: true } }

/** Slides from one page of a menu to another. motion.ts does it, once it has loaded. */
export const paging: { turn?: (menu: HTMLElement, before: { at: DOMRect; page: HTMLElement; top: number }, back: boolean) => void } = {}

/** Call it while drawing, which is the last moment that the other page is still there, and what it gives back once the new one is. */
export function usePages(ref: RefObject<HTMLElement | null>, page: boolean | number = 0) {
  const shown = useRef(page), before = useRef<{ at: DOMRect; page: HTMLElement; top: number } | null>(null), el = ref.current
  if (el && shown.current !== page) before.current = { at: el.getBoundingClientRect(), page: el.cloneNode(true) as HTMLElement, top: el.scrollTop }
  return () => {
    const back = page < shown.current
    shown.current = page
    if (before.current) paging.turn?.(ref.current!, before.current, back)
    before.current = null
  }
}

const items = 'button:enabled, a[href]'
/** How far every menu opens from its button. --gap in style.css is the same, for those that a style puts there. */
const gap = 6
/** Where a button is for a menu under it. It is a bit smaller while it is pressed, which doesn't count. */
export function boxOf(el: HTMLElement) {
  const r = el.getBoundingClientRect(), w = el.offsetWidth, h = el.offsetHeight
  return new DOMRect(r.x + (r.width - w) / 2, r.y + (r.height - h) / 2, w, h)
}
/** A menu that stays inside the window. It opens `under` a button, and above it when there is no room, or at a place. `other` is where its right side goes when there is no room. */
export function Menu({ under, x = under!.left, y = under!.bottom + gap, other, width, page, label, take, dialog, close, children }: { under?: DOMRect; x?: number; y?: number; other?: number; width?: number; page?: boolean; label: string; take: boolean | 'menu'; /** It has more than a list of choices. */ dialog?: boolean | undefined; close: () => void; children: ComponentChildren }) {
  const ref = useRef<HTMLDivElement>(null), typed = useRef({ text: '', at: 0 })
  const turn = usePages(ref, page)
  useLayoutEffect(() => {
    const el = ref.current!, above = under && under.top - gap
    if (width) el.style.minWidth = Math.max(190, width) + 'px'
    if (above !== undefined) el.style.maxHeight = Math.floor(Math.max(above, innerHeight - y)) - 9 + 'px'
    el.style.left = '' // the place of an earlier page would limit the width
    const w = el.offsetWidth, h = el.offsetHeight
    el.style.left = Math.max(8, x + w > innerWidth - 8 ? Math.min(other ?? x, innerWidth - 8) - w : x) + 'px'
    el.style.top = Math.max(8, above !== undefined && y + h > innerHeight - 8 ? above - h : Math.min(y, innerHeight - h - 8)) + 'px'
    // It slides out from where it was opened. Only a menu next to another one goes sideways.
    if (el.offsetTop < y && y + h > innerHeight - 8) el.style.setProperty('--from', '0 8px')
    if (other! < x) el.style.setProperty('--from', el.offsetLeft < x ? '8px 0' : '-8px 0')
    el.querySelector('[aria-checked=true]')?.scrollIntoView({ block: 'nearest' })
    // After a finger, a ring around the first item would look like a choice already made.
    if (take) (take !== 'menu' && (el.querySelector<HTMLElement>('[data-first]') ?? el.querySelector<HTMLElement>(items)) || el).focus()
    turn()
  }, [page])
  const key = (e: KeyboardEvent) => {
    e.stopPropagation()
    if (dialog) { if (e.key === 'Escape') { e.preventDefault(); close() } return }
    const all = [...ref.current!.querySelectorAll<HTMLElement>(items)].filter((b) => b.closest('[role=menu]') === ref.current)
    const i = all.indexOf(document.activeElement as HTMLElement)
    const to = { ArrowDown: i + 1, ArrowUp: i < 0 ? -1 : i - 1, Home: 0, End: -1 }[e.key]
    // Typing goes to the next item that starts with it.
    if (e.key.length === 1 && !e.metaKey && !e.ctrlKey && !e.altKey && (e.key !== ' ' || e.timeStamp - typed.current.at < 500)) {
      const t = typed.current, text = (e.timeStamp - t.at < 500 ? t.text : '') + e.key.toLowerCase()
      typed.current = { text, at: e.timeStamp }
      // The same letter again goes on to the one after it.
      const same = [...text].every((c) => c === text[0]), from = Math.max(0, i + (same ? 1 : 0))
      const found = [...all.slice(from), ...all.slice(0, from)].find((b) => b.textContent!.trim().toLowerCase().startsWith(same ? text[0]! : text))
      if (found) { e.preventDefault(); return found.focus() }
    }
    if (e.key === ' ' && document.activeElement?.matches('a')) { e.preventDefault(); all[i]?.click() }
    if (to !== undefined) { e.preventDefault(); all.at(to % all.length)?.focus() }
    if (e.key === 'Escape' || e.key === 'Tab' || e.key === 'ArrowLeft' && other !== undefined) { e.preventDefault(); close() }
  }
  return <div ref={ref} class="pop ctx" role={dialog ? 'dialog' : 'menu'} aria-label={label} tabIndex={-1} onKeyDown={key}>{children}</div>
}
