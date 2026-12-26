// The menu of a card: on a right click, after holding it with a finger, or with M on
// the card that has the focus.
import { signal } from '@preact/signals'
import type { ComponentChildren } from 'preact'
import { useLayoutEffect, useRef, useState } from 'preact/hooks'
import { Archive, ArrowDownToLine, ArrowRight, ArrowUpToLine, ChevronLeft, ChevronRight, Link, Maximize2, Pencil } from 'lucide'
import { archiveCard, moveCard } from './actions'
import { dropped, holding } from './drag'
import { turn } from './motion'
import { go } from './router'
import { cardPath, problem, role, type ShownBoard } from './store'
import { toast } from './toast'
import { icon, question } from './ui'

const Open = icon(Maximize2), Rename = icon(Pencil), Move = icon(ArrowRight), Top = icon(ArrowUpToLine), Bottom = icon(ArrowDownToLine), Copy = icon(Link), Box = icon(Archive), More = icon(ChevronRight)
export const Back = icon(ChevronLeft)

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

const items = 'button:enabled, a[href]'
/** A menu that stays inside the window. `other` is where its right side goes when there is no room, and `above` its bottom. */
export function Menu({ x, y, other, above, width, page, label, take, close, children }: { x: number; y: number; other?: number; above?: number; width?: number; page?: boolean; label: string; take: boolean | 'menu'; close: () => void; children: ComponentChildren }) {
  const ref = useRef<HTMLDivElement>(null), typed = useRef({ text: '', at: 0 })
  const shown = useRef(page), before = useRef<{ at: DOMRect; page: HTMLElement; top: number } | null>(null)
  // The last moment that the other page is still there.
  if (ref.current && shown.current !== page) before.current = { at: ref.current.getBoundingClientRect(), page: ref.current.cloneNode(true) as HTMLElement, top: ref.current.scrollTop }
  useLayoutEffect(() => {
    const el = ref.current!
    shown.current = page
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
    if (before.current) turn(el, before.current, !page)
    before.current = null
  }, [page])
  const key = (e: KeyboardEvent) => {
    e.stopPropagation()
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
  return <div ref={ref} class="pop ctx" role="menu" aria-label={label} tabIndex={-1} onKeyDown={key}>{children}</div>
}

export function CardMenu({ b, rename, follow }: { b: ShownBoard; rename: (id: string) => void; follow: (id: string) => void }) {
  const m = cardMenu.value
  const list = m && b.lists.find((l) => b.cards.get(l.id)!.some((c) => c.id === m.id))
  // Somebody else can archive the card meanwhile.
  return list ? <Shown key={`${m.id} ${m.x} ${m.y}`} b={b} list={list.id} m={m} rename={rename} follow={follow} /> : null
}

function Shown({ b, list, m, rename, follow }: { b: ShownBoard; list: string; m: NonNullable<typeof cardMenu.value>; rename: (id: string) => void; follow: (id: string) => void }) {
  const { id } = m, cards = b.cards.get(list)!, i = cards.findIndex((c) => c.id === id)
  const [sub, setSub] = useState<{ x: number; y: number; other: number; keys: boolean } | null>(null)
  const parent = useRef<HTMLButtonElement>(null), timer = useRef(0)
  const close = () => { cardMenu.value = null; if (!m.finger) document.querySelector<HTMLElement>(`[data-card="${id}"]`)?.focus({ preventScroll: true }) }
  const pick = (act: () => void) => () => { close(); act() }
  const move = (to: string, index: number) => pick(() => {
    // The mouse stays where it was, to go on with the next card.
    if (m.keys) follow(id)
    moveCard(b.board.id, id, to, index, !!b.lists.find((l) => l.id === to)?.collapsed)
  })
  const lists = (keys: boolean) => { clearTimeout(timer.current); const r = parent.current!.getBoundingClientRect(); setSub({ x: r.right + 2, y: r.top - 7, other: r.left - 2, keys }) }
  // The pointer may cross other items on its way to the lists.
  const elsewhere = () => { clearTimeout(timer.current); timer.current = window.setTimeout(() => setSub(null), 220) }
  const back = () => { setSub(null); parent.current?.focus() }
  const copy = () => {
    const no = () => { problem.value = 'The link couldn’t be copied. Open the card and copy its address.' }
    navigator.clipboard?.writeText(location.origin + cardPath(id)).then(() => toast('Link copied', 'link'), no) ?? no()
  }
  const item = (Icon: typeof Open, text: string, act: () => void, off = false) => <button class="item" role="menuitem" disabled={off} onClick={act} onPointerEnter={elsewhere}><Icon />{text}</button>
  const paged = !!m.finger && !!sub
  const to = b.lists.map((l) => <button key={l.id} class="item" role="menuitem" disabled={l.id === list} onClick={move(l.id, -1)}><span class="dot" data-lc={l.color} /><span class="cut">{l.name}</span></button>)
  return (
    <div class="veil" onClickCapture={(e) => { if (dropped()) e.stopPropagation() }} onClick={(e) => { if (e.target === e.currentTarget) close() }}
      onContextMenu={(e) => {
        e.preventDefault()
        if (e.target !== e.currentTarget) return
        const under = document.elementsFromPoint(e.clientX, e.clientY).map((x) => x.closest<HTMLElement>('[data-card]')).find(Boolean)
        if (under) cardMenu.value = { id: under.dataset.card!, x: e.clientX, y: e.clientY, keys: false }
        else close()
      }}>
      {/* A phone has no room for two menus next to each other, so there the lists are a second page. */}
      <Menu x={m.x} y={m.y} page={paged} label={paged ? 'Move to' : cards[i]!.title} take={m.finger ? 'menu' : true} close={paged ? back : close}>
      {role.value === 'read' ? <>{item(Open, 'Open', pick(() => go(cardPath(id))))}{item(Copy, 'Copy link', pick(copy))}</> : paged ? <>{item(Back, 'Back', back)}{to}</> : <>
        {item(Open, 'Open', pick(() => go(cardPath(id))))}
        {item(Rename, 'Rename', pick(() => rename(id)))}
        <button class="item" role="menuitem" aria-haspopup="menu" aria-expanded={!!sub} ref={parent} onPointerEnter={(e) => { if (e.pointerType !== 'touch') lists(false) }} onClick={(e) => lists(!e.detail)}
          onKeyDown={(e) => { if (e.key === 'ArrowRight') { e.preventDefault(); lists(true) } }}><Move />Move to<More /></button>
        {item(Top, 'Move to top', move(list, 0), i === 0)}
        {item(Bottom, 'Move to bottom', move(list, -1), i === cards.length - 1)}
        {item(Copy, 'Copy link', pick(copy))}
        {item(Box, 'Archive', pick(() => { question.value = { title: 'Archive this card?', text: 'It leaves the board. You can bring it back from the archive.', label: 'Archive', safe: true, yes: () => archiveCard(b.board.id, id) } }))}
      </>}
      </Menu>
      {sub && !m.finger && <div class="sub" onPointerEnter={() => clearTimeout(timer.current)}>
        <Menu key={String(sub.keys)} x={sub.x} y={sub.y} other={sub.other} label="Move to" take={sub.keys} close={back}>
          {to}
        </Menu>
      </div>}
    </div>
  )
}
