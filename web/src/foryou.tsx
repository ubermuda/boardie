// Every card that is assigned to the person, by board.
import { Clock } from 'lucide'
import { useEffect, useState } from 'preact/hooks'
import { get } from './api'
import { Page } from './bar'
import { boardPath, expectCard, shownBoards, shownMine, touched, until, watchBoards } from './store'
import type { Assigned, AssignedCard } from './types'
import { Act, By, icon, nameOf, Time, Wait } from './ui'

const Past = icon(Clock)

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
function Done({ d }: { d: Assigned['done'][number] }) {
  const [cards, set] = useState<AssignedCard[] | null>(null), all = shownMine.value
  const load = () => until(async () => { set((await get<Assigned>('/cards/assigned?list=' + d.listId)).cards) })
  useEffect(() => { if (cards) load() }, [all?.seq])
  return <>
    <div class="older"><Act class="item" quiet aria-expanded={!!cards} act={async () => cards ? set(null) : load()}><Past />{cards ? `Hide ${d.listName}` : `${d.count} more in ${d.listName}`}</Act></div>
    {cards?.map((c) => <Front key={c.id} c={c} />)}
  </>
}

export function ForYou() {
  const all = shownMine.value, boards = shownBoards.value
  useEffect(watchBoards, [])
  const parts = all && boards?.map((b) => ({ b, cards: all.cards.filter((c) => c.boardId === b.id), done: all.done.filter((d) => d.boardId === b.id) })).filter((p) => p.cards.length + p.done.length)
  return (
    <Page><div class="wrap thin fy">
      <h1>For you</h1>
      {!parts ? <Wait /> : <>
        {!all!.cards.length && <div class="empty"><h2>Nothing is waiting for you</h2><p class="hint big">Cards that are assigned to you show up here, from all your boards.</p></div>}
        {parts.map(({ b, cards, done }) => (
          <section key={b.id} aria-label={b.name}>
            <h2><span class="dot" data-c={b.color} /><a href={boardPath(b.id)}>{b.name}</a></h2>
            {cards.map((c) => <Front key={c.id} c={c} />)}
            {done.map((d) => <Done key={d.listId} d={d} />)}
          </section>
        ))}
        {all!.more && <p class="hint">These are the last 500. There are more, older than these.</p>}
      </>}
    </div></Page>
  )
}
