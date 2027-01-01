// Every card that is assigned to the person, by board.
import { Clock } from 'lucide'
import { signal } from '@preact/signals'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { get } from './api'
import { Page } from './bar'
import { daysTo } from './due'
import { go } from './router'
import { boardPath, expectCard, shownBoards, shownMine, touched, until, watchBoards } from './store'
import type { Assigned, AssignedCard, BoardSummary } from './types'
import { last } from './walk'
import { Act, By, Due, icon, nameOf, Seg, Time, Wait } from './ui'

const Past = icon(Clock)

/** How the page was left, for each time it is in the history: going back to it, such as by closing a card, continues there. */
type Place = { top: number; on: string | null; done: Map<string, AssignedCard[]> }
const places = new Map<number, Place>()
function placeHere() {
  const at: number = history.state?.place ?? Date.now()
  history.replaceState({ ...history.state, place: at }, '')
  let p = places.get(at)
  if (!p) places.set(at, p = { top: 0, on: null, done: new Map() })
  return p
}

/** Whether the cards are by date, which this browser remembers, and not by board. */
const byDate = signal(localStorage.getItem('forYou') === 'date')

/** With `on` it says on which board it is. */
function Front({ c, on, due, done }: { c: AssignedCard; on?: BoardSummary | undefined; due?: boolean; done?: boolean }) {
  const m = c.lastComment, early = () => expectCard(c.id)
  return (
    <a class={'card ' + (touched.value.get(c.id) ?? '')} href={'/b/' + c.code} data-id={c.id} onPointerEnter={early} onFocus={early}>
      <span class="title">{c.title}</span><span class="on">{c.due && due && <Due day={c.due} done={done} />}<span class="at" data-lc={c.listColor}>{c.listName}</span></span>
      {(on || !c.assignee) && <span class="meta">{on && <span><span class="dot" data-c={on.color} />{on.name}</span>}{!c.assignee && <span>Assigned to nobody</span>}</span>}
      {m && <span class="lastc"><By a={m.author} /><span><b>{nameOf(m.author)}</b><Time at={m.createdAt} /> {m.text}</span></span>}
    </a>
  )
}

/** The cards in a list that means done. They are only loaded when somebody wants to see them. */
function Done({ d, on, open }: { d: Assigned['done'][number]; on?: BoardSummary | undefined; open: Place['done'] }) {
  const [cards, set] = useState(open.get(d.listId) ?? null), all = shownMine.value
  const load = () => until(async () => { set((await get<Assigned>('/cards/assigned?list=' + d.listId)).cards) })
  useEffect(() => { if (cards) load() }, [all?.seq])
  useEffect(() => { cards ? open.set(d.listId, cards) : open.delete(d.listId) }, [cards])
  return <>
    <div class="older"><Act class="item" quiet aria-expanded={!!cards} act={async () => cards ? set(null) : load()}><Past />{cards ? `Hide ${d.listName}` : `${d.count} ${on ? '' : 'more '}in ${d.listName}${on ? ' on ' + on.name : ''}`}</Act></div>
    {cards?.map((c) => <Front key={c.id} c={c} on={on} due done />)}
  </>
}

export function ForYou() {
  const all = shownMine.value, boards = shownBoards.value
  const [place] = useState(placeHere), wrap = useRef<HTMLDivElement>(null)
  useEffect(watchBoards, [])
  useLayoutEffect(() => {
    const el = wrap.current!, page = el.parentElement!
    if (place.on) el.querySelector<HTMLElement>(`a[href="${place.on}"]`)?.focus({ preventScroll: true })
    page.scrollTop = place.top
    // Somebody went on to other cards from the one they opened here.
    const a = last.path && el.querySelector<HTMLElement>(`a[href="${last.path}"]`)
    if (a) { a.scrollIntoView({ block: 'nearest' }); if (place.on) a.focus({ preventScroll: true }) }
    last.path = ''
    return () => {
      place.top = page.scrollTop
      // Only for the keyboard: the page scrolls along with a focused card when a comment moves it.
      place.on = el.querySelector(':focus-visible')?.getAttribute('href') ?? null
    }
  }, [])
  // The open card then goes through the cards in the order they have here.
  const open = (e: MouseEvent) => {
    const a = (e.target as Element).closest<HTMLAnchorElement>('.card')
    if (!a || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return
    e.preventDefault()
    go(a.pathname, false, { ids: [...wrap.current!.querySelectorAll<HTMLElement>('.card')].map((c) => c.dataset.id!) })
  }
  // Each card glides from its old place to the new one.
  const from = useRef<Map<string, number> | null>(null), cards = () => [...wrap.current!.querySelectorAll<HTMLElement>('.card')]
  useLayoutEffect(() => {
    for (const el of from.current && !matchMedia('(prefers-reduced-motion: reduce)').matches ? cards() : []) {
      const y = (from.current!.get(el.dataset.id!) ?? NaN) - el.getBoundingClientRect().top
      if (y) el.animate({ translate: [`0 ${y}px`, '0 0'] }, { duration: 380, easing: 'cubic-bezier(.65, 0, .35, 1)' })
    }
    from.current = null
  }, [byDate.value])
  const sort = (to: string) => {
    from.current = new Map(cards().map((el) => [el.dataset.id!, el.getBoundingClientRect().top]))
    byDate.value = to === 'date'
    localStorage.setItem('forYou', to)
  }
  const on = (c: { boardId: string }) => boards?.find((b) => b.id === c.boardId), left = (c: AssignedCard) => c.due ? daysTo(c.due) : Infinity
  const soon = (c: AssignedCard) => left(c) <= (on(c)?.dueSoon ?? 7), inOrder = (all: AssignedCard[]) => all.sort((a, b) => left(a) - left(b) || 0)
  const parts = !all || !boards ? null : byDate.value
    ? [...['Late', 'Soon', 'Later', 'No date'].map((name) => ({ key: name, name, b: undefined, cards: inOrder(all.cards.filter((c) => name === (left(c) < 0 ? 'Late' : soon(c) ? 'Soon' : c.due ? 'Later' : 'No date'))), done: [] as Assigned['done'] })), { key: 'done', name: 'Done', b: undefined, cards: [], done: all.done }]
    : boards.map((b) => { const its = all.cards.filter((c) => c.boardId === b.id); return { key: b.id, name: b.name, b, cards: [...inOrder(its.filter(soon)), ...its.filter((c) => !soon(c))], done: all.done.filter((d) => d.boardId === b.id) } })
  return (
    <Page><div class="wrap thin fy" ref={wrap} onClick={open}>
      <div class="t1"><h1>For you</h1>{!!all?.cards.length && <Seg label="Sort" options={[{ id: 'board', label: 'By board' }, { id: 'date', label: 'By date' }]} value={byDate.value ? 'date' : 'board'} pick={sort} />}</div>
      {!parts ? <Wait /> : <>
        {!all!.cards.length && <div class="empty"><h2>Nothing is waiting for you</h2><p class="hint big">Cards that are assigned to you show up here, from all your boards. So do cards with a due date that nobody has.</p></div>}
        {parts.filter((p) => p.cards.length + p.done.length).map(({ key, name, b, cards, done }) => (
          <section key={key} aria-label={name}>
            <h2>{b ? <><span class="dot" data-c={b.color} /><a href={boardPath(b.id)}>{name}</a></> : name}</h2>
            {cards.map((c) => <Front key={c.id} c={c} on={b ? undefined : on(c)} due={!b || soon(c)} />)}
            {done.map((d) => <Done key={d.listId} d={d} on={b ? undefined : on(d)} open={place.done} />)}
          </section>
        ))}
        {all!.more && <p class="hint">These are the last 500. There are more, older than these.</p>}
      </>}
    </div></Page>
  )
}
