import { Page } from './bar'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { signal } from '@preact/signals'
import { archiveBoard, archiveCard, archiveList, boardColors, createCard, createList, listColors, moveCard, moveList, updateBoard, updateList } from './actions'
import { CardMenu, cardMenu, held, menuAt } from './cardmenu'
import { cancel, drag, dropped, press } from './drag'
import { settle } from './folds'
import { mount } from './solid/board'
import { recall, recent } from './recap'
import { canEdit, expectCard, loadBoard, run, shownBoard, type ShownBoard } from './store'
import type { List } from './types'
import { Act, Cog, Edit, focus, Plus, Pop, question, saving, State, useLeave, Wait } from './ui'

const adding = signal<string | null>(null) // list a card is being added to
const menu = signal<string | null>(null) // list whose menu is open
const renaming = signal<string | null>(null) // a list or a card
let wantFocus: string | null = null

const cardEl = (id: string) => document.querySelector<HTMLElement>(`[data-card="${id}"]`)

export function BoardScreen({ id, card }: { id: string; card: boolean }) {
  const b = shownBoard(id).value
  const [missing, setMissing] = useState(false)
  useEffect(() => { setMissing(false); if (!shownBoard(id).peek()) loadBoard(id).catch(() => setMissing(true)) }, [id])
  useEffect(() => () => { adding.value = menu.value = renaming.value = cardMenu.value = null; cancel() }, [id])
  useEffect(() => {
    if (card) return
    const key = (e: KeyboardEvent) => keys(e, id)
    addEventListener('keydown', key)
    return () => removeEventListener('keydown', key)
  }, [id, card])

  if (missing) return <Page><div class="wrap"><h1>This board doesn’t exist</h1><p class="hint big">It may have been deleted. <a href="/">See your boards</a></p></div></Page>
  if (!b) return <main class="lists"><Wait /></main>
  if (b.board.archivedAt) return (
    <Page><div class="wrap"><h1>{b.board.name} is archived</h1><p class="hint big gapped">Restore it to use it again.</p><Act class="btn" act={() => run('POST', `/boards/${id}/restore`)}>Restore</Act></div></Page>
  )
  return <Lists b={b} />
}

function Lists({ b }: { b: ShownBoard }) {
  const at = useRef<HTMLDivElement>(null)
  useEffect(() => settle(b.board.id, b.lists), [b])
  useLayoutEffect(() => mount(at.current!, b.board.id), [b.board.id])
  return <>
    <div class="held" ref={at} />
    <CardMenu b={b} rename={(id) => { if (canEdit()) renaming.value = id }} follow={(id) => { wantFocus = id }} />
  </>
}
export const refocus = () => { if (wantFocus) { cardEl(wantFocus)?.focus({ preventScroll: false }); wantFocus = null } }
export const follow = (id: string) => { wantFocus = id }
export { adding, menu, renaming, ListMenu, AddCard, AddList, cardDown, cardClick, cardNear, cardFar }

function ListMenu({ list: l, index, last, collapse }: { list: List; index: number; last: boolean; collapse: (e: MouseEvent) => void }) {
  const close = () => { menu.value = null }
  return (
    <Pop close={close} style="top:48px;right:6px;width:268px">
      <p class="lab">Color</p>
      <div class="sws">{listColors.map((c) => <button key={c} class="sw" data-lc={c} aria-label={c === 'none' ? 'No color' : c} aria-pressed={l.color === c} onClick={() => updateList(l.id, { color: c })}>{c === 'none' ? '–' : ''}</button>)}</div>
      <label class="l" for="limit">Card limit</label>
      <input class="field" id="limit" type="number" min="0" inputMode="numeric" placeholder="No limit" defaultValue={l.cardLimit ? String(l.cardLimit) : ''}
        onKeyDown={(e) => { if (e.key === 'Enter') { e.currentTarget.blur(); close() } }}
        onChange={(e) => { const n = Math.min(9999, Math.max(0, parseInt(e.currentTarget.value, 10) || 0)); if (n !== l.cardLimit) updateList(l.id, { cardLimit: n }) }} />
      <p class="hint" style="margin:6px 0 8px">Past the limit the list is outlined. You can still add cards.</p>
      {index > 0 && <button class="item" onClick={() => moveList(l.boardId, l.id, index - 1)}>Move left</button>}
      {!last && <button class="item" onClick={() => moveList(l.boardId, l.id, index + 1)}>Move right</button>}
      <button class="item" onClick={collapse}>Collapse</button>
      <button class="item" onClick={() => { close(); question.value = { title: `Archive ${l.name}?`, text: 'The list and its cards leave the board. You can bring them back from the archive.', label: 'Archive', safe: true, yes: () => { if (adding.peek() === l.id) adding.value = null; archiveList(l.boardId, l.id) } } }}>Archive list</button>
    </Pop>
  )
}

const cardDown = (e: PointerEvent) => press(e, 'card', (e.currentTarget as HTMLElement).dataset.board!, held)
const cardClick = (e: MouseEvent) => { if (dropped()) e.preventDefault() }
let soon: ReturnType<typeof setTimeout>
const cardNear = (e: Event) => {
  const id = (e.currentTarget as HTMLElement).dataset.card!
  clearTimeout(soon)
  soon = setTimeout(expectCard, 60, id)
}
const cardFar = () => clearTimeout(soon)

function AddCard({ list, gone }: { list: List; gone: boolean }) {
  const [title, setTitle] = useState('')
  const [busy, setBusy] = useState(false)
  const box = useRef<HTMLInputElement>(null)
  const restore = async () => { setBusy(true); await run('POST', `/lists/${list.id}/restore`); setBusy(false); box.current?.focus() }
  const add = () => {
    const t = title.trim()
    if (!t || !canEdit()) return
    createCard(list.boardId, list.id, t).then((ok) => { if (!ok) setTitle((v) => v || t) })
    setTitle('')
    box.current?.focus()
    requestAnimationFrame(() => box.current?.closest('.cards')?.scrollTo({ top: 1e9 }))
  }
  const cancelAdd = () => { if (adding.peek() === list.id) adding.value = null }
  const form = useLeave<HTMLFormElement>(cancelAdd)
  useLayoutEffect(() => { box.current?.focus({ preventScroll: true }); box.current?.closest('.cards')?.scrollTo({ top: 1e9 }) }, [])
  return (
    <form class="draft" ref={form} onSubmit={(e) => { e.preventDefault(); if (gone) { if (!busy) restore() } else add() }} onKeyDown={(e) => { if (e.key === 'Escape') { e.stopPropagation(); cancelAdd() } }}>
      <input class="field" aria-label="Card title" placeholder="Card title" maxLength={500} ref={box} value={title} onInput={(e) => setTitle(e.currentTarget.value)} />
      {gone && <p class="hint" role="status">This list was archived. Restore it to add the card.</p>}
      <div class="acts"><button class="btn sm" type="submit" {...saving(busy)}>{gone ? 'Restore list' : 'Add card'}</button><button class="btn sm sec" type="button" onClick={cancelAdd}>Cancel</button></div>
    </form>
  )
}

function AddList({ board }: { board: string }) {
  const [open, setOpen] = useState(false)
  return open ? <NewList board={board} close={() => setOpen(false)} /> : <button class="addl" onClick={() => setOpen(true)}><Plus />Add a list</button>
}

function NewList({ board, close }: { board: string; close: () => void }) {
  const [name, setName] = useState('')
  const form = useLeave<HTMLFormElement>(close)
  return (
    <form class="list new" ref={form} onSubmit={(e) => { e.preventDefault(); if (name.trim() && canEdit()) { createList(board, name.trim()); close() } }} onKeyDown={(e) => { if (e.key === 'Escape') close() }}>
      <input class="field" aria-label="List name" placeholder="List name" maxLength={200} ref={focus} value={name} onInput={(e) => setName(e.currentTarget.value)} />
      <div class="acts"><button class="btn sm" type="submit">Add list</button><button class="btn sm sec" type="button" onClick={close}>Cancel</button></div>
    </form>
  )
}

/** The board's name in the bar, with its menu. */
export function BoardMenu({ id }: { id: string }) {
  const b = shownBoard(id).value?.board
  const [open, setOpen] = useState(false)
  if (!b) return null
  return (
    <div class="bm">
      <button class="bn" data-tip="Board settings" aria-expanded={open} onClick={() => setOpen(!open)}><span>{b.name}</span><Cog /></button>
      {open && <Pop close={() => setOpen(false)} style="left:0;width:272px">
        <label class="l" for="bname">Board name</label>
        <Edit id="bname" value={b.name} maxLength={200} save={(name) => updateBoard(id, { name })} />
        <label class="l" for="bcode" style="margin-top:14px">Code<State id={'code:' + id} /></label>
        <Edit id="bcode" class="field caps" value={b.code} maxLength={10} autocomplete="off" autocapitalize="characters" spellcheck={false} aria-describedby="bcodeh" save={(code) => run('PATCH', '/boards/' + id, { code }, 'code:' + id)} />
        <p class="hint" id="bcodeh" style="margin:6px 0 0">Cards are {b.code || 'HOME'}-1, {b.code || 'HOME'}-2, and so on. After a change, old links keep working.</p>
        <p class="lab" style="margin-top:14px">Color</p>
        <div class="sws wide">{boardColors.map((c) => <button key={c} class="sw" data-c={c} style="background:var(--g)" aria-label={c} aria-pressed={b.color === c} onClick={() => updateBoard(id, { color: c })} />)}</div>
        <button class="item" style="margin-top:8px" onClick={() => { setOpen(false); if (!recent.value) recall() }}>Recent changes</button>
        <button class="item" onClick={() => { setOpen(false); question.value = { title: `Archive ${b.name}?`, text: 'The board leaves your boards, with everything on it. You can bring it back from the archive.', label: 'Archive', safe: true, yes: () => { history.pushState({ inApp: true }, '', '/'); dispatchEvent(new PopStateEvent('popstate')); archiveBoard(id) } } }}>Archive this board</button>
      </Pop>}
    </div>
  )
}

/* Keyboard */

function keys(e: KeyboardEvent, id: string) {
  if (e.key === 'Escape' && drag.peek()) return cancel()
  const t = e.target as HTMLElement
  if (/^(INPUT|TEXTAREA)$/.test(t.tagName) || e.metaKey || e.ctrlKey || e.altKey || document.querySelector('dialog[open]')) return
  const b = shownBoard(id).peek()
  if (!b) return
  const on = t.closest<HTMLElement>('[data-card]')?.dataset.card
  const open = b.lists.filter((l) => !l.collapsed), k = e.key.toLowerCase()
  const li = open.findIndex((l) => b.cards.get(l.id)!.some((c) => c.id === on))
  const cards = li >= 0 ? b.cards.get(open[li]!.id)! : [], i = cards.findIndex((c) => c.id === on)
  if (k === 'n' && open.length) { e.preventDefault(); menu.value = null; adding.value = (open[li] ?? open[0]!).id; return }
  if (k === 'a' && i >= 0) {
    const next = cards[i + 1] ?? cards[i - 1]
    if (next && canEdit()) wantFocus = next.id
    return archiveCard(id, on!)
  }
  if (k === 'm' && i >= 0) { e.preventDefault(); return menuAt(cardEl(on!)!) }
  if (!k.startsWith('arrow')) return
  if (i < 0) {
    const first = open.map((l) => b.cards.get(l.id)![0]).find(Boolean)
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
    if (to) { wantFocus = on!; moveCard(id, on!, to.id, Math.min(i, b.cards.get(to.id)!.length)) }
    return
  }
  for (let j = li + step; open[j]; j += step) {
    const other = b.cards.get(open[j]!.id)!
    if (other.length) return cardEl(other[Math.min(i, other.length - 1)]!.id)?.focus()
  }
}
