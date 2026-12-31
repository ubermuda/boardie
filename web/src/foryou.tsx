// Every card that is assigned to the person, by board.
import { Clock } from 'lucide'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { get } from './api'
import { Page } from './bar'
import { boardPath, expectCard, shownBoards, shownMine, touched, until, watchBoards } from './store'
import type { Assigned, AssignedCard } from './types'
import { Act, By, icon, nameOf, Time, Wait } from './ui'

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

function Front({ c }: { c: AssignedCard }) {
  const m = c.lastComment, early = () => expectCard(c.id)
  return (
    <a class={'card ' + (touched.value.get(c.id) ?? '')} href={'/b/' + c.code} onPointerEnter={early} onFocus={early}>
      <span class="title">{c.title}</span><span class="at" data-lc={c.listColor}>{c.listName}</span>
      {m && <span class="lastc"><By a={m.author} /><span><b>{nameOf(m.author)}</b> {m.text}</span><Time at={m.createdAt} /></span>}
    </a>
  )
}

/** The cards in a list that means done. They are only loaded when somebody wants to see them. */
function Done({ d, open }: { d: Assigned['done'][number]; open: Place['done'] }) {
  const [cards, set] = useState(open.get(d.listId) ?? null), all = shownMine.value
  const load = () => until(async () => { set((await get<Assigned>('/cards/assigned?list=' + d.listId)).cards) })
  useEffect(() => { if (cards) load() }, [all?.seq])
  useEffect(() => { cards ? open.set(d.listId, cards) : open.delete(d.listId) }, [cards])
  return <>
    <div class="older"><Act class="item" quiet aria-expanded={!!cards} act={async () => cards ? set(null) : load()}><Past />{cards ? `Hide ${d.listName}` : `${d.count} more in ${d.listName}`}</Act></div>
    {cards?.map((c) => <Front key={c.id} c={c} />)}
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
    return () => {
      place.top = page.scrollTop
      // Only for the keyboard: the page scrolls along with a focused card when a comment moves it.
      place.on = el.querySelector(':focus-visible')?.getAttribute('href') ?? null
    }
  }, [])
  const parts = all && boards?.map((b) => ({ b, cards: all.cards.filter((c) => c.boardId === b.id), done: all.done.filter((d) => d.boardId === b.id) })).filter((p) => p.cards.length + p.done.length)
  return (
    <Page><div class="wrap thin fy" ref={wrap}>
      <h1>For you</h1>
      {!parts ? <Wait /> : <>
        {!all!.cards.length && <div class="empty"><h2>Nothing is waiting for you</h2><p class="hint big">Cards that are assigned to you show up here, from all your boards.</p></div>}
        {parts.map(({ b, cards, done }) => (
          <section key={b.id} aria-label={b.name}>
            <h2><span class="dot" data-c={b.color} /><a href={boardPath(b.id)}>{b.name}</a></h2>
            {cards.map((c) => <Front key={c.id} c={c} />)}
            {done.map((d) => <Done key={d.listId} d={d} open={place.done} />)}
          </section>
        ))}
        {all!.more && <p class="hint">These are the last 500. There are more, older than these.</p>}
      </>}
    </div></Page>
  )
}
