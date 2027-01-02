import { Bar, Page } from './bar'
import { Component, type JSX } from 'preact'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { signal, useComputed } from '@preact/signals'
import { Clock, Eye, ListFilter } from 'lucide'
import { find } from './app'
import { archiveCard, createCard, createList, moveCard, renameCard, updateList } from './actions'
import { cardContext, cardMenu, held, menuAt } from './cardmenu'
import { daysTo } from './due'
import { cancel, drag, dropped, missed, over, press } from './drag'
import { kept } from './drafts'
import { fold, settle } from './folds'
import { isTyping, letters } from './keyboard'
import { Cards, Name, Panel, Row } from './lists'
import { colorOf } from './labels'
import { byPosition, canEdit, expectCard, filter, openView, showing, loadAgents, loadBoard, loadOlder, opened, shownAgents, role, run, shared, shownBoard, states, touched, type ShownBoard, type Touch, until } from './store'
import { phone } from './theme'
import { toast } from './toast'
import type { Card, List } from './types'
import { Act, Cog, Dots, Edit, focus, Fold, Heads, icon, later, list as names, Mark, others, plural, Plus, saving, Signs, State, Tags, useDraft, useLeave, Wait } from './ui'

const Past = icon(Clock), Look = icon(Eye, 14), Sift = icon(ListFilter)
const Share = later(() => import('./rest').then((m) => m.Share))
const CardMenu = later(() => import('./rest').then((m) => m.CardMenu)), ListMenu = later(() => import('./rest').then((m) => m.ListMenu)), BoardPanel = later(() => import('./rest').then((m) => m.BoardPanel))
const FilterMenu = later(() => import('./rest').then((m) => m.FilterMenu)), Gets = later(() => import('./rest').then((m) => m.Gets))
const reads = () => role.value === 'read'

export const adding = signal<string | null>(null) // list a card is being added to
export const menu = signal<string | null>(null) // list whose menu is open
/** What cards show on the board whose settings are open, also while it is being chosen. */
export const trying = signal('')
const renaming = signal<string | null>(null) // a list or a card
let wantFocus: string | null = null
let typed = '' // the title of the card that is being added

const cardEl = (id: string) => document.querySelector<HTMLElement>(`[data-card="${id}"]`)

export function BoardScreen({ id, card }: { id: string; card: boolean }) {
  const b = shownBoard(id).value
  const [missing, setMissing] = useState(false)
  // Also when it goes away while it is open.
  useEffect(() => { setMissing(false); if (!b) until(() => loadBoard(id)).then((ok) => setMissing(!ok)) }, [id, !b])
  // Who a card can be assigned to, before one is opened.
  useEffect(() => { if (!shownAgents.peek()) until(loadAgents) }, [])
  useEffect(() => () => { adding.value = menu.value = renaming.value = cardMenu.value = null; cancel() }, [id])
  useEffect(() => {
    if (card) return
    const key = (e: KeyboardEvent) => keys(e, id)
    addEventListener('keydown', key)
    return () => removeEventListener('keydown', key)
  }, [id, card])
  useLayoutEffect(() => { if (wantFocus) { cardEl(wantFocus)?.focus(); wantFocus = null } })

  if (missing) return <Page><div class="wrap"><h1>This board doesn’t exist</h1><p class="hint big">It may have been deleted, or it isn’t shared with you any more. <a href="/">See your boards</a></p></div></Page>
  if (!b) return <main class="lists"><Wait /></main>
  if (b.board.archivedAt) return (
    <Page><div class="wrap"><h1>{b.board.name} is archived</h1>{b.role === 'admin' ? <><p class="hint big gapped">Restore it to use it again.</p><Act class="btn" act={() => run('POST', `/boards/${id}/restore`)}>Restore</Act></> : <p class="hint big">One of its admins can restore it.</p>}</div></Page>
  )
  return <Lists b={b} />
}

/**
 * How many cards of each list are on the page. A large board starts with those
 * that fit on the screen, so that they show at once. The others follow right after.
 */
function useRoom(most: number, all: boolean): number {
  const [room, setRoom] = useState(() => { const fit = Math.ceil((innerHeight || screen.height) / 50) + 4; return fit < most ? fit : Infinity })
  const step = useRef(20)
  useEffect(() => {
    if (room === Infinity) return
    if (all) return setRoom(Infinity)
    let timer = 0
    // Once a frame has been drawn, so that the page keeps reacting.
    const frame = requestAnimationFrame(() => { timer = window.setTimeout(() => { const next = room + step.current; step.current = Math.min(100, step.current * 2); setRoom(next < most ? next : Infinity) }) })
    return () => { cancelAnimationFrame(frame); clearTimeout(timer) }
  }, [room, all])
  return all ? Infinity : room
}

function Lists({ b }: { b: ShownBoard }) {
  const d = drag.value
  const hole = useComputed(() => drag.value?.kind === 'list' ? over.value?.index ?? -1 : -1).value
  const out: JSX.Element[] = []
  let at = 0
  // The list a card is being written in stays until the card is done, also
  // when somebody archives the list meanwhile.
  const on = adding.value, before = useRef<List[]>([])
  // A new card goes below all the others, so then they have to be there.
  const room = useRoom(Math.max(0, ...[...b.seen.values()].map((c) => c.length)), !!on)
  const gone = on && typed.trim() && !b.lists.some((l) => l.id === on) ? before.current.find((l) => l.id === on) : undefined
  const lists = gone ? [...b.lists, gone].sort(byPosition) : b.lists
  before.current = lists
  useEffect(() => settle(b.board.id, b.lists), [b])
  // What is in the hand can be archived by somebody else.
  const lost = !!d && !d.box && (d.kind === 'list' ? !b.lists.some((l) => l.id === d.id) : ![...b.cards.values()].some((cs) => cs.some((c) => c.id === d.id)))
  useEffect(() => { if (lost) { toast(`${d!.title} was archived meanwhile`, 'archived'); cancel() } }, [lost])
  const space = () => <div key="hole" class="hole" style={`width:${d!.w}px;height:${Math.min(d!.h, 260)}px`} />
  for (const l of lists) {
    if (l === gone) { out.push(<Column key={l.id} list={l} board={b.board} cards={[]} count={{ all: 0, older: 0, away: 0, last: [] }} room={room} index={0} last moving={false} gone />); continue }
    const i = b.lists.indexOf(l)
    const moving = d?.kind === 'list' && d.id === l.id
    if (!moving && hole === at) out.push(space())
    if (!moving) at++
    out.push(<Column key={l.id} list={l} board={b.board} cards={b.seen.get(l.id)!} count={b.counts.get(l.id)!} room={room} index={i} last={i === b.lists.length - 1} moving={moving} />)
  }
  if (d?.kind === 'list' && hole >= at) out.push(space())
  return (
    <>
      <Row lists={lists} hole={hole}>{out}{!reads() && <AddList board={b.board.id} />}</Row>
      <OpenMenu b={b} rename={(id) => { if (canEdit()) renaming.value = id }} follow={(id) => { wantFocus = id }} />
    </>
  )
}

/** The menu of a card only loads once there is one. */
const OpenMenu = (props: Parameters<typeof CardMenu>[0]) => cardMenu.value && <CardMenu {...props} />

/** 1,234 is 1.2k. */
const short = (n: number) => n < 1000 ? n : Math.floor(n / 100) / 10 + 'k'

function Column({ list: l, board: b, cards, count: { all, older, away, last: fresh }, room, index, last, moving, gone }: { list: List; board: ShownBoard['board']; cards: Card[]; count: { all: number; older: number; away: number; last: Card[] }; room: number; index: number; last: boolean; moving: boolean; gone?: boolean }) {
  const hole = useComputed(() => over.value?.list === l.id ? over.value.index : -1).value
  const aim = useComputed(() => drag.value?.kind === 'card' && over.value?.list === l.id).value
  const lifted = useComputed(() => drag.value?.kind === 'card' && cards.some((c) => c.id === drag.value!.id) ? drag.value.id : '').value
  const writing = useComputed(() => cards.some((c) => c.id === renaming.value) ? renaming.value : '').value
  const isRenaming = useComputed(() => renaming.value === l.id).value
  const menuOpen = useComputed(() => menu.value === l.id).value
  const isAdding = useComputed(() => adding.value === l.id).value
  const front = trying.value || b.cardFront, hot = touched.value, saves = states.value, open = opened.value.includes(l.id), some = showing.value.length > 0
  const said = l.cardLimit && !some ? `${plural(all, 'card')}, limit ${l.cardLimit}` : some || cards.length < all ? `${cards.length} of ${plural(all, 'card')}` : plural(all, 'card')
  // When a recent card leaves, an older one takes its place.
  const lacks = !some && away > 0 && !l.showDays && cards.length < l.showLast
  useEffect(() => { if (lacks) loadOlder(l.boardId, l.id) }, [lacks, cards.length])
  // It stays open while somebody is busy in it, and collapses after that.
  const shut = l.collapsed && !gone && !isAdding && !isRenaming && !menuOpen
  const down = (e: PointerEvent) => { if (!gone && !reads()) press(e, 'list', l.boardId) }
  // Only the keyboard keeps the focus here. After a click, a stray Space would undo it.
  const collapse = (e: MouseEvent) => { menu.value = null; if (isAdding) adding.value = null; if (dropped() || l.collapsed !== shut || shut && missed(e)) return; fold(l, !shut); if (!e.detail) requestAnimationFrame(() => document.querySelector<HTMLElement>(`[data-list="${l.id}"] :is(.fold, .open)`)?.focus({ preventScroll: true })) }

  if (shut) return (
    <Panel shut data-lc={l.color} data-list={l.id} data-title={l.name} data-shut="y" data-aim={aim ? 'y' : undefined} style={moving ? 'display:none' : ''}>
      <button class="open" onPointerDown={down} onClick={collapse} aria-label={`Expand ${l.name}`}><span>{short(some ? cards.length : all)}</span><span class="side"><Name text={l.name} /></span></button><State id={l.id} />
    </Panel>
  )
  const items: JSX.Element[] = []
  let n = 0
  const space = () => items.push(<div key="hole" class="hole" style={`height:${drag.peek()?.h ?? 0}px`} />)
  for (const c of cards.length > room ? cards.slice(0, room) : cards) {
    const gone = c.id === lifted
    if (!gone && hole === n++) space()
    items.push(<Front key={c.id} card={c} front={front} due={!l.done && !!c.due && daysTo(c.due) <= b.dueSoon} less={shared.value} colors={b.labelPlace !== 'hidden' && c.labels?.filter((x) => !shared.value.includes(x)).map((x) => colorOf(b, x)).join(' ')} up={b.labelPlace === 'above'} lift={gone} old={(open || some) && !fresh.includes(c)} edit={c.id === writing} touch={hot.get(c.id)} state={saves.get(c.id)} />)
  }
  if (hole >= n) space()
  return (
    <Panel shut={false} data-lc={l.color} data-list={gone ? undefined : l.id} data-title={l.name} data-over={l.cardLimit > 0 && all > l.cardLimit ? 'y' : 'n'} aria-label={l.name} style={moving ? 'display:none' : ''}>
      <div class="lh" onPointerDown={down}>
        {isRenaming
          ? <Edit aria-label="List name" take={focus} held={l.id} again={() => { renaming.value ??= l.id }} value={l.name} save={(name) => updateList(l.id, { name })} done={() => { renaming.value = null }} />
          : reads() ? <span class="name still"><Name text={l.name} /></span> : <button class="name" data-tip="Rename" onClick={() => { if (!gone && !dropped() && canEdit()) renaming.value = l.id }}><Name text={l.name} /></button>}
        <span class="num" role="img" aria-label={said} data-tip={said}>{l.cardLimit && !some ? `${all}/${l.cardLimit}` : some || cards.length < all ? `${cards.length} of ${short(all)}` : short(all)}</span>
        <State id={l.id} />
        {!gone && <button class="ico fold" aria-label={`Collapse ${l.name}`} data-tip="Collapse" onClick={collapse}><Fold /></button>}
        {!gone && !reads() && <button class="ico" aria-label={`Options for ${l.name}`} aria-expanded={menuOpen} onClick={() => { menu.value = menuOpen ? null : l.id }}><Dots /></button>}
      </div>
      {menuOpen && <ListMenu list={l} index={index} last={last} collapse={collapse} />}
      {older > 0 && !some && <div class="older">
        <Act class="item" quiet aria-expanded={open} act={async () => { if (!open && older === away) await loadOlder(l.boardId, l.id); opened.value = open ? opened.value.filter((x) => x !== l.id) : [...opened.value, l.id] }}><Past />{open ? 'Hide older cards' : `Show ${away > 100 ? `100 of ${short(older)}` : older} older card${older === 1 ? '' : 's'}`}</Act>
        {open && away > 0 && <Act class="item" quiet act={() => loadOlder(l.boardId, l.id)}>Show more</Act>}
      </div>}
      <Cards hole={hole}>{items}{isAdding && <AddCard list={l} board={b} gone={!!gone} />}</Cards><Bar />
      {!isAdding && !reads() && <button class="item add" onClick={() => { adding.value = l.id }}><Plus />{kept('n' + l.id) ? 'Continue your card' : 'Add a card'}</button>}
    </Panel>
  )
}

const cardDown = (e: PointerEvent) => { if (!reads()) press(e, 'card', (e.currentTarget as HTMLElement).dataset.board!, held) }
const cardClick = (e: MouseEvent) => { if (dropped()) e.preventDefault() }
let soon: ReturnType<typeof setTimeout>
const cardNear = (e: Event) => {
  const id = (e.currentTarget as HTMLElement).dataset.card!
  clearTimeout(soon)
  soon = setTimeout(expectCard, 60, id)
}
const cardFar = () => clearTimeout(soon)

interface FrontProps { card: Card; less: string[]; front: string; due: boolean; colors: string | false | undefined; up: boolean; lift: boolean; old: boolean; edit: boolean; touch: Touch | undefined; state: 'saving' | 'saved' | undefined }
/** The front of a card. Only drawn again when something on it changed. */
class Front extends Component<FrontProps> {
  override shouldComponentUpdate(next: Readonly<FrontProps>) {
    return (Object.keys(next) as (keyof FrontProps)[]).some((k) => next[k] !== this.props[k])
  }
  render() {
    const { card: c, less, front, due, colors, up, lift, old, edit, touch, state } = this.props
    const tags = colors && <Tags all={c.labels!.filter((l) => !less.includes(l))} colors={colors} up={up} />
    const meta = <>{!up && tags}<Signs c={c} front={front} due={due} /><Mark state={state} /></>
    // Enter and Escape give the focus back to the card.
    if (edit) return (
      <a class="card" data-card={c.id} data-board={c.boardId} data-title={c.title} onKeyDownCapture={(e) => { if (/^(Enter|Escape)$/.test(e.key) && !e.isComposing) wantFocus = c.id }}>
        {up && tags}<Edit multiline aria-label="Card title" maxLength={500} take={focus} held={c.id} again={() => { renaming.value ??= c.id }} value={c.title} save={(title) => renameCard(c.id, title)} done={() => { renaming.value = null }} />
        {meta}
      </a>
    )
    return (
      <a href={'/b/' + (c.code || c.id)} draggable={false} class={'card' + (lift ? ' lift' : '') + (old ? ' old' : '') + (touch ? ' ' + touch : '')} data-card={c.id} data-board={c.boardId} data-title={c.title}
        onPointerDown={cardDown} onClick={cardClick} onPointerEnter={cardNear} onPointerLeave={cardFar} onFocus={cardNear} onContextMenu={cardContext}>
        {up && tags}<span class="title">{c.title}</span>
        {meta}
      </a>
    )
  }
}

function AddCard({ list, board, gone }: { list: List; board: ShownBoard['board']; gone: boolean }) {
  const [title, setTitle] = useDraft('n' + list.id)
  const [busy, setBusy] = useState(false)
  const box = useRef<HTMLInputElement>(null)
  typed = title
  useEffect(() => () => { typed = '' }, [])
  const restore = async () => { setBusy(true); await run('POST', `/lists/${list.id}/restore`); setBusy(false); box.current?.focus() }
  const add = () => {
    const t = title.trim()
    if (!t || !canEdit()) return
    createCard(list.boardId, list.id, t).then((ok) => { if (!ok && !kept('n' + list.id)) setTitle(t) })
    setTitle('')
    box.current?.focus()
    requestAnimationFrame(() => box.current?.closest('.cards')?.scrollTo({ top: 1e9 }))
  }
  const cancelAdd = () => { if (adding.peek() === list.id) adding.value = null }
  const form = useLeave<HTMLFormElement>(cancelAdd)
  useLayoutEffect(() => { box.current?.focus({ preventScroll: true }); box.current?.closest('.cards')?.scrollTo({ top: 1e9 }) }, [])
  return (
    <form class="draft" ref={form} onSubmit={(e) => { e.preventDefault(); if (gone) { if (!busy) restore() } else add() }} onKeyDown={(e) => { if (e.key === 'Escape') { e.stopPropagation(); cancelAdd() } }}>
      <input class="field" aria-label="Card title" placeholder="Card title" maxLength={500} data-kept ref={box} value={title} onInput={(e) => setTitle(e.currentTarget.value)} />
      {gone && <p class="hint" role="status">This list was archived. Restore it to add the card.</p>}
      {filter.value.length > 0 && <Gets b={board} />}
      <div class="acts"><button class="btn sm" type="submit" {...saving(busy)}>{gone ? 'Restore list' : 'Add card'}</button><button class="btn sm sec" type="button" onClick={() => { setTitle(''); cancelAdd() }}>Cancel</button></div>
    </form>
  )
}

function AddList({ board }: { board: string }) {
  const [open, setOpen] = useState(false)
  return open ? <NewList board={board} close={() => setOpen(false)} again={() => setOpen(true)} /> : <button class="addl" onClick={() => setOpen(true)}><Plus />{kept('n' + board) ? 'Continue your list' : 'Add a list'}</button>
}

function NewList({ board, close, again }: { board: string; close: () => void; again: () => void }) {
  const [name, setName] = useDraft('n' + board)
  const form = useLeave<HTMLFormElement>(close)
  return (
    <form class="list new" ref={form} onSubmit={(e) => { e.preventDefault(); const n = name.trim(); if (n && canEdit()) { setName(''); createList(board, n).then((ok) => { if (!ok && !kept('n' + board)) { setName(n); again() } }); close() } }} onKeyDown={(e) => { if (e.key === 'Escape') close() }}>
      <input class="field" aria-label="List name" placeholder="List name" maxLength={200} data-kept ref={focus} value={name} onInput={(e) => setName(e.currentTarget.value)} />
      <div class="acts"><button class="btn sm" type="submit">Add list</button><button class="btn sm sec" type="button" onClick={() => { setName(''); close() }}>Cancel</button></div>
    </form>
  )
}

/** Whether the window to share the board is open. */
const sharing = signal(false)

/** The board's name in the bar, with its menu. */
export function BoardMenu({ id }: { id: string }) {
  const shown = shownBoard(id).value, b = shown?.board
  const [open, setOpen] = useState(false), v = openView.value
  if (!b) return null
  const admin = shown.role === 'admin'
  return (
    <div class="bm">
      <button class="bn" data-tip={v && !reads() ? 'View settings' : admin ? 'Board settings' : 'About this board'} aria-expanded={open} onClick={() => setOpen(!open)}>{v ? <span class="bv"><span class="gr">{b.name} / </span><span class="vn" key={v.id}>{v.name}</span></span> : <span>{b.name}</span>}{!reads() && <Cog />}</button>
      {open && <BoardPanel id={id} b={b} admin={admin} close={() => setOpen(false)} share={() => { setOpen(false); sharing.value = true }} soon={Share.preload} />}
    </div>
  )
}

/** Whether the menu that filters the board is open. */
const sifting = signal(false)
export function BoardFilter({ id }: { id: string }) {
  const b = shownBoard(id).value, open = sifting.value
  useEffect(() => () => { sifting.value = false }, [])
  return b && !b.board.archivedAt ? <div class="bm fm">
    <button class="bn fb" aria-label="Filter" aria-haspopup="dialog" aria-expanded={open} data-on={filter.value.length > 0} onPointerEnter={FilterMenu.preload} onClick={() => { sifting.value = !open }}><Sift /><span>Filter</span></button>
    {open && <FilterMenu b={b} close={() => { sifting.value = false }} />}
  </div> : null
}

/** Who else is on the board, on the other side of the bar. */
export function BoardPeople({ id }: { id: string }) {
  const shown = shownBoard(id).value
  useEffect(() => () => { sharing.value = false }, [])
  if (!shown) return null
  const rest = others(shown.people)
  return <>
    <State id={id} />
    {rest.length > 0 && <button class="with" aria-label={`Shared with ${names(rest.map((p) => p.name))}`} data-tip={`Shared with ${names(rest.map((p) => p.name))}`} onPointerEnter={Share.preload} onClick={() => { sharing.value = true }}><Heads people={rest} /></button>}
    {reads() && <span class="tag" role="img" aria-label="Read-only"><Look /><span>Read-only</span></span>}
    {sharing.value && <Share id={id} close={() => { sharing.value = false }} />}
  </>
}

/* Keyboard */

function keys(e: KeyboardEvent, id: string) {
  const t = e.target as HTMLElement
  if (isTyping(e) || e.metaKey || e.ctrlKey || e.altKey || document.querySelector('dialog[open]')) return
  const b = shownBoard(id).peek()
  if (!b) return
  const on = t.closest<HTMLElement>('[data-card]')?.dataset.card
  const open = b.lists.filter((l) => !l.collapsed), k = letters.value || e.key.length > 1 ? e.key.toLowerCase() : ''
  const li = open.findIndex((l) => b.seen.get(l.id)!.some((c) => c.id === on))
  const cards = li >= 0 ? b.seen.get(open[li]!.id)! : [], i = cards.findIndex((c) => c.id === on)
  if (k === 'm' && i >= 0) { e.preventDefault(); return menuAt(cardEl(on!)!) }
  if (k === 'f') { e.preventDefault(); phone.matches ? find() : sifting.value = true; return }
  if (reads() && (e.shiftKey || !k.startsWith('arrow'))) return
  if (k === 'n' && open.length) { e.preventDefault(); menu.value = null; adding.value = (open[li] ?? open[0]!).id; return }
  if (k === 'a' && i >= 0) {
    const next = cards[i + 1] ?? cards[i - 1]
    if (next && canEdit()) wantFocus = next.id
    return archiveCard(id, on!)
  }
  if (!k.startsWith('arrow')) return
  if (i < 0) {
    const first = open.map((l) => b.seen.get(l.id)![0]).find(Boolean)
    if (first && t === document.body) { e.preventDefault(); cardEl(first.id)?.focus() }
    return
  }
  e.preventDefault()
  if (k === 'arrowup' || k === 'arrowdown') {
    const j = i + (k === 'arrowup' ? -1 : 1)
    if (j < 0 || j >= cards.length) return
    if (e.shiftKey) { wantFocus = on!; moveCard(id, on!, open[li]!.id, j) } else cardEl(cards[j]!.id)?.focus()
    return
  }
  const step = k === 'arrowleft' ? -1 : 1
  if (e.shiftKey) {
    const to = open[li + step]
    if (to) { wantFocus = on!; moveCard(id, on!, to.id, Math.min(i, b.seen.get(to.id)!.length)) }
    return
  }
  for (let j = li + step; open[j]; j += step) {
    const other = b.seen.get(open[j]!.id)!
    if (other.length) return cardEl(other[Math.min(i, other.length - 1)]!.id)?.focus()
  }
}
