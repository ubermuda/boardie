// Where a day is picked for a card. A click only picks, and Save keeps it.
import { Ban, ChevronLeft, ChevronRight } from 'lucide'
import { useLayoutEffect, useRef, useState } from 'preact/hooks'
import { dateCard } from './actions'
import { later, today, written } from './due'
import type { Card } from './types'
import { icon } from './ui'

const Before = icon(ChevronLeft, 20, 2), After = icon(ChevronRight, 20, 2), None = icon(Ban)
const month = (day: string) => day.slice(0, 7)

export function Calendar({ c, close }: { c: Card; close: () => void }) {
  const now = today.value, was = c.due ?? '', [picked, pick] = useState(was), [shown, show] = useState(month(was || now))
  const first = shown + '-01', begins = new Date(first).getUTCDay(), next = month(later(first, 31))
  const days = Array.from({ length: 31 }, (_, i) => later(first, i)).filter((d) => month(d) === shown), stop = days.find((d) => d === picked) ?? days.find((d) => d === now) ?? first
  const choose = (day: string) => { pick(day); show(month(day)) }
  // The other month is still there while this one is drawn, and slides out as it comes in.
  const box = useRef<HTMLDivElement>(null), before = useRef({ shown, page: null as Node | null, height: 0 }), to = useRef('')
  if (before.current.shown !== shown && box.current) {
    before.current = { ...before.current, page: box.current.firstChild!.cloneNode(true), height: box.current.offsetHeight }
    // After a quick click, one is still sliding out. It goes first, or Preact puts the new month behind it.
    while (box.current.children[1]) box.current.lastChild!.remove()
  }
  useLayoutEffect(() => {
    const el = box.current!, { page, height, shown: from } = before.current, way = from < shown ? 100 : -100, how = { duration: 240, easing: 'ease-out' }
    before.current = { shown, page: null, height }
    if (to.current) el.querySelector<HTMLElement>(`[data-day="${to.current}"]`)?.focus()
    to.current = ''
    if (!page || matchMedia('(prefers-reduced-motion: reduce)').matches) return
    const old = page as HTMLElement
    old.inert = true
    el.append(old)
    el.animate({ height: [height + 'px', (el.firstChild as HTMLElement).offsetHeight + 'px'] }, how)
    el.firstElementChild!.animate({ translate: [way + '%', '0%'] }, how)
    const end = () => old.remove()
    old.animate({ translate: ['0%', -way + '%'] }, { ...how, fill: 'forwards' }).finished.then(end, end)
  }, [shown])
  const key = (e: KeyboardEvent) => {
    if (e.key === 'Tab') {
      // Tab stays in the calendar, which covers the page.
      const all = [...(e.currentTarget as HTMLElement).querySelectorAll<HTMLButtonElement>('button:enabled')].filter((b) => b.tabIndex >= 0 && !b.closest('[inert]')), back = e.shiftKey
      if (e.target === all.at(back ? 0 : -1)) { e.preventDefault(); all.at(back ? -1 : 0)!.focus() }
    }
    const by = { ArrowLeft: -1, ArrowRight: 1, ArrowUp: -7, ArrowDown: 7 }[e.key], from = (e.target as HTMLElement).dataset.day
    if (!by || !from) return
    e.preventDefault()
    const day = later(from, by)
    if (month(day) === shown) box.current!.querySelector<HTMLElement>(`[data-day="${day}"]`)!.focus()
    else { to.current = day; show(month(day)) }
  }
  return (
    <div class="cal" onKeyDown={key}>
      <div class="quick">{([['Today', 0], ['Tomorrow', 1], ['Monday', 8 - new Date(now).getUTCDay()]] as const).map(([name, n]) => <button key={name} class="btn sm sec" onClick={() => choose(later(now, n))}>{name}</button>)}</div>
      <div class="mon"><b aria-live="polite">{written(first, { month: 'long', year: 'numeric' })}</b><button class="ico" aria-label="Previous month" onClick={() => show(month(later(first, -1)))}><Before /></button><button class="ico" aria-label="Next month" onClick={() => show(next)}><After /></button></div>
      {/* 2023 began with a Sunday. */}
      <div class="days" aria-hidden="true">{days.slice(0, 7).map((_, i) => <span key={i}>{written('2023-01-0' + (i + 1), { weekday: 'short' }).slice(0, 2)}</span>)}</div>
      <div class="run" ref={box}><div class="days" key={shown}>{days.map((d, i) => <button key={d} data-day={d} data-first={d === stop ? '' : undefined} tabIndex={d === stop ? 0 : -1} class={d < now ? 'past' : d === now ? 'now' : ''} style={i ? '' : `grid-column:${begins + 1}`} aria-label={written(d, { weekday: 'long', month: 'long', day: 'numeric' })} aria-pressed={d === picked} onClick={() => pick(d)}>{i + 1}</button>)}</div></div>
      <div class="ok">{(was || picked) && <button class="item" aria-pressed={!picked} onClick={() => pick('')}><None />No date</button>}<button class="btn sm" disabled={picked === was} onClick={() => { close(); dateCard(c.id, picked) }}>Save</button></div>
    </div>
  )
}
