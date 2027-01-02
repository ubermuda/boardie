import { signal } from '@preact/signals'
import type { JSX } from 'preact'
import { useEffect, useRef } from 'preact/hooks'
import { Archive, Bookmark, Eye } from 'lucide'
import { archiveBoard } from './actions'
import { Page } from './bar'
import { arrange, dropped } from './drag'
import { dueOf, fits, picksOf } from './filters'
import { Ordered } from './order'
import { boardPath, loadBoard, session, shownBoard, shownBoards, viewPath, watchBoards } from './store'
import type { BoardSummary, View } from './types'
import { Heads, icon, later, others, Opener, plural, question, State, Wait } from './ui'
import bird from '../node_modules/bird.svg?url'

const Look = icon(Eye, 14), Box = icon(Archive, 18)
export const Mark = icon(Bookmark)
const NewBoard = later(() => import('./rest').then((m) => m.NewBoard))

/** Asks before a board goes to the archive. `first` runs just before it does. */
export function askArchive(id: string, name: string, first?: () => void) {
  question.value = { title: `Archive ${name}?`, text: 'The board leaves your boards, with everything on it. You can bring it back from the archive.', label: 'Archive', safe: true, yes: () => { first?.(); archiveBoard(id) } }
}

/** Whether the form for a new board is open. */
export const newBoard = signal(false)

/** The views of a board. Whoever can change its cards can drag them into another order. */
export const Views = ({ b, children }: { b: BoardSummary; children: (v: View, at: { class: string }) => JSX.Element }) => b.views.length > 1 && b.role !== 'read' ? <Ordered class="views" all={b.views} move={(id, index) => arrange.view?.(b.id, id, index)}>{children}</Ordered> : <>{b.views.map((v) => children(v, { class: '' }))}</>

/** How many cards of each list a view has. */
const inEach = (b: BoardSummary, v: View) => { const open = shownBoard(b.id).value, me = session.value.person?.id; return !open || [...open.counts.values()].some((c) => c.away) ? v.cardsPerList ?? [] : open.lists.map((l) => open.cards.get(l.id)!.filter((c) => fits(picksOf(v), c, dueOf(c, l.done, b.dueSoon), me)).length) }

export function BoardsScreen() {
  const all = shownBoards.value
  const making = newBoard.value, setMaking = (on: boolean) => { newBoard.value = on }
  const opener = useRef<HTMLButtonElement>(null), close = () => { setMaking(false); opener.current?.focus() }
  useEffect(() => () => setMaking(false), [])
  useEffect(watchBoards, [])
  const tile = (b: BoardSummary, v?: View) => {
    const each = v ? inEach(b, v) : b.cardsPerList, n = each.reduce((t, c) => t + c, 0), early = () => { loadBoard(b.id).catch(() => {}) }
    return <>
      <a class="tile" draggable={false} data-c={b.color} href={v ? viewPath(b.id, v) : boardPath(b.id)} onClick={(e) => { if (dropped()) e.preventDefault() }} onPointerEnter={early} onFocus={early}>
        <span><span class="thead"><span class="tn">{v ? <><Mark />{v.name}</> : b.views.length ? 'All cards' : b.name}</span>{!v && b.people.length > 1 && <Heads people={others(b.people)} />}</span><span class="ts">{!v && plural(each.length, 'list') + ', '}{plural(n, 'card')}{!v && <State id={b.id} />}</span>{!v && b.role === 'read' && <span class="tag"><Look />Read-only</span>}</span>
        <span class="bars" aria-hidden="true">{each.slice(0, 6).map((c, i) => <span key={i} style={`height:${Math.min(76, 12 + c * 17)}px`} />)}</span>
      </a>
      {!v && b.role === 'admin' && <button class="ico" aria-label={`Archive ${b.name}`} data-tip="Archive this board" onClick={(e) => {
        // After a key, the focus goes on to the board next to it.
        const spot = e.currentTarget.closest('[data-board]')!, near = e.detail ? null : spot.nextElementSibling ?? spot.previousElementSibling
        askArchive(b.id, b.name, () => { if (!e.detail) setTimeout(() => (near?.querySelector('a') ?? opener.current)?.focus()) })
      }}><Box /></button>}
    </>
  }
  return (
    <Page><div class="wrap">
      <div class="head"><h1>Your boards</h1><Opener open={making} button={opener} onClick={() => setMaking(!making)}>New board</Opener></div>
      {making && <NewBoard close={close} leave={() => setMaking(false)} />}
      {!all && <Wait />}
      {all?.length === 0 && <div class="empty"><img src={bird} width="210" height="150" alt="" /><h2>Create your first board</h2><p class="hint big">Only you see it, until you share it.<br />Boards that others share with you show up here too.</p></div>}
      {all && <Ordered class="tiles" all={all}>{(b, at) => b.views.length ? <section key={b.id} {...at} class={'grp' + at.class} aria-label={b.name}><h2>{b.name}</h2><div class="tiles">
        <div class="spot">{tile(b)}</div><Views b={b}>{(v, at) => <div key={v.id} {...at} class={'spot' + at.class}>{tile(b, v)}</div>}</Views>
      </div></section> : <div key={b.id} {...at} class={'spot' + at.class}>{tile(b)}</div>}</Ordered>}
    </div></Page>
  )
}
