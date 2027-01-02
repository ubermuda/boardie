import { signal } from '@preact/signals'
import type { JSX } from 'preact'
import { useEffect, useRef } from 'preact/hooks'
import { Archive, Bookmark, Eye } from 'lucide'
import { archiveBoard } from './actions'
import { Page } from './bar'
import { arrange, dropped } from './drag'
import { Ordered } from './order'
import { boardPath, loadBoard, shownBoards, viewPath, watchBoards } from './store'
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
export const Views = ({ b, class: name, children }: { b: BoardSummary; class: string; children: (v: View, at: { class: string }) => JSX.Element }) => b.views.length > 1 && b.role !== 'read' ? <Ordered class={name} all={b.views} move={(id, index) => arrange.view?.(b.id, id, index)}>{children}</Ordered> : <div class={name}>{b.views.map((v) => children(v, { class: '' }))}</div>

export function BoardsScreen() {
  const all = shownBoards.value
  const making = newBoard.value, setMaking = (on: boolean) => { newBoard.value = on }
  const opener = useRef<HTMLButtonElement>(null), close = () => { setMaking(false); opener.current?.focus() }
  useEffect(() => () => setMaking(false), [])
  useEffect(watchBoards, [])
  const tile = (b: BoardSummary) => {
    const each = b.cardsPerList, early = () => { loadBoard(b.id).catch(() => {}) }, its = { draggable: false, onClick: (e: Event) => { if (dropped()) e.preventDefault() }, onPointerEnter: early, onFocus: early }
    return <>
      <div class="tile" data-c={b.color}>
        <div><a {...its} class="tb" href={boardPath(b.id)}><span class="thead"><span class="tn">{b.name}</span>{b.people.length > 1 && <Heads people={others(b.people)} />}</span><span class="ts">{plural(each.length, 'list')}, {plural(each.reduce((t, c) => t + c, 0), 'card')}<State id={b.id} /></span>{b.role === 'read' && <span class="tag"><Look />Read-only</span>}</a>
          {b.views.length > 0 && <Views b={b} class="vpills">{(v, at) => <a key={v.id} {...its} {...at} class={'vpill' + at.class} href={viewPath(b.id, v)}><Mark size={13} /><span class="cut">{v.name}</span></a>}</Views>}</div>
        <span class="bars" aria-hidden="true">{each.slice(0, 6).map((c, i) => <span key={i} style={`height:${Math.min(76, 12 + c * 17)}px`} />)}</span>
      </div>
      {b.role === 'admin' && <button class="ico" aria-label={`Archive ${b.name}`} data-tip="Archive this board" onClick={(e) => {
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
      {all && <Ordered class="tiles" all={all}>{(b, at) => <div key={b.id} {...at} class={'spot' + at.class}>{tile(b)}</div>}</Ordered>}
    </div></Page>
  )
}
