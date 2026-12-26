/** @jsxImportSource solid-js */
// The lists of a board in Solid. The rest of the app stays in Preact: menus and
// forms are put in here as they are.
import { effect, type ReadonlySignal } from '@preact/signals'
import { MessageSquare, Paperclip, SquareCheck, TextAlignStart, ChevronsRightLeft, Ellipsis, Plus, type IconNode } from 'lucide'
import { h, render as preact, type VNode } from 'preact'
import { batch, createEffect, createMemo, createSignal, For, onCleanup, onMount, Show, untrack, type Accessor, type Signal } from 'solid-js'
import { render } from 'solid-js/web'
import { AddCard, adding, AddList, cardClick, cardDown, cardFar, cardNear, follow, ListMenu, menu, refocus, renaming } from '../board'
import { renameCard, updateList } from '../actions'
import { Bar } from '../bar'
import { cardContext } from '../cardmenu'
import { numberOf } from '../codes'
import { drag, dropped, ghost, missed, over, press } from '../drag'
import { fold } from '../folds'
import { canEdit, shownBoard, states, touched, type Touch } from '../store'
import type { Card, List } from '../types'
import { Edit, focus, Mark, plural } from '../ui'

// Changes of what the app knows arrive together, once per task.
const due = new Set<() => void>()
const flush = () => { const all = [...due]; due.clear(); batch(() => { for (const f of all) f() }); refocus() }
function use<T>(s: ReadonlySignal<T>): Accessor<T> {
  const [v, set] = createSignal(s.peek())
  let first = true, next: T
  const put = () => set(() => next)
  onCleanup(effect(() => { next = s.value; if (first) { first = false; return } if (!due.size) queueMicrotask(flush); due.add(put) }))
  return v
}

/** Something of the Preact app, inside of this. */
function Island(p: { of: () => VNode<any> }) {
  let el!: HTMLDivElement
  onMount(() => { createEffect(() => preact(p.of(), el)); onCleanup(() => preact(null, el)) })
  return <div style="display:contents" ref={el} />
}

const icon = (shape: IconNode, size = 16, line = 1.7) => {
  let made: Element | undefined
  return (label?: string) => {
    if (!made) {
      const t = document.createElement('template')
      t.innerHTML = `<svg width="${size}" height="${size}" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="${line * 24 / size}" stroke-linecap="round" stroke-linejoin="round" ${label ? `role="img" aria-label="${label}"` : 'aria-hidden="true"'}>${shape.map(([tag, at]) => `<${tag} ${Object.entries(at).map(([k, v]) => `${k}="${v}"`).join(' ')}/>`).join('')}</svg>`
      made = t.content.firstElementChild!
    }
    return made.cloneNode(true) as Element
  }
}
const Text = icon(TextAlignStart), Check = icon(SquareCheck), Speech = icon(MessageSquare), Clip = icon(Paperclip), Fold = icon(ChevronsRightLeft, 20), Dots = icon(Ellipsis, 20, 2.6), More = icon(Plus, 16, 2.1)

interface Shown { card: Card; lift: boolean; edit: boolean; touch: Touch | undefined; state: 'saving' | 'saved' | undefined }
const same = (a: Shown, b: Shown) => a.card === b.card && a.lift === b.lift && a.edit === b.edit && a.touch === b.touch && a.state === b.state

function Front(p: { of: Accessor<Shown> }) {
  const c = () => p.of().card, code = () => c().code && '#' + numberOf(c().code)
  const meta = () => (
    <span class="meta">
      <Show when={c().hasDescription}><span>{Text('Has a description')}</span></Show>
      <Show when={c().itemsTotal > 0}><span>{Check('Checklist')}{c().itemsDone}/{c().itemsTotal}</span></Show>
      <Show when={c().comments > 0}><span>{Speech('Comments')}{c().comments}</span></Show>
      <Show when={c().attachments > 0}><span>{Clip('Attachments')}{c().attachments}</span></Show>
      <span class="cid" data-s={p.of().state}><span>{code()}</span><Show when={p.of().state}>{(s) => <span class="mark" data-s={s()} aria-hidden="true" />}</Show></span>
    </span>
  )
  return (
    <Show when={p.of().edit} fallback={
      <a href={'/b/' + (c().code || c().id)} draggable={false} class={'card' + (p.of().lift ? ' lift' : '') + (p.of().touch ? ' ' + p.of().touch : '')} data-card={c().id} data-board={c().boardId} data-title={c().title}
        onPointerDown={cardDown} onClick={cardClick} onPointerEnter={cardNear} onPointerLeave={cardFar} onFocus={cardNear} onContextMenu={cardContext}>
        <span class="title">{c().title}</span>
        {meta()}
      </a>}>
      <a class="card" data-card={c().id} data-board={c().boardId} data-title={c().title} on:keydown={{ capture: true, handleEvent: (e: KeyboardEvent) => { if (/^(Enter|Escape)$/.test(e.key) && !e.isComposing) follow(c().id) } }}>
        <Island of={() => h(Edit, { multiline: true, 'aria-label': 'Card title', maxLength: 500, take: focus, value: untrack(c).title, save: (title: string) => renameCard(untrack(c).id, title), done: () => { renaming.value = null } } as never)} />
        {meta()}
      </a>
    </Show>
  )
}

const hole = 'hole'
function Column(p: { list: Accessor<List>; cards: Accessor<Card[]>; index: Accessor<number>; last: Accessor<boolean> }) {
  const l = p.list, id = l().id
  const d = use(drag), o = use(over), open = use(menu), add = use(adding), rename = use(renaming), hot = use(touched), saves = use(states)
  const at = createMemo(() => o()?.list === id ? o()!.index : -1)
  const lifted = createMemo(() => d()?.kind === 'card' ? d()!.id : '')
  const shut = createMemo(() => l().collapsed && add() !== id && rename() !== id && open() !== id)
  const isAdding = createMemo(() => add() === id), menuOpen = createMemo(() => open() === id), isRenaming = createMemo(() => rename() === id)
  // One signal per card, so that a change only touches that card.
  const each = new Map<string, Signal<Shown>>()
  const filled = createMemo(() => {
    const cards = p.cards(), h = hot(), s = saves(), up = lifted(), edit = rename()
    batch(() => { for (const c of cards) {
      const now: Shown = { card: c, lift: c.id === up, edit: c.id === edit, touch: h.get(c.id), state: s.get(c.id) }, was = each.get(c.id)
      was ? was[1](now) : each.set(c.id, createSignal(now, { equals: same }))
    } })
    return cards
  })
  const rows = createMemo(() => {
    const out: string[] = [], up = lifted(), hole_ = at()
    let n = 0
    for (const c of filled()) { if (c.id !== up && hole_ === n++) out.push(hole); out.push(c.id) }
    if (hole_ >= n) out.push(hole)
    return out
  })
  const down = (e: PointerEvent) => press(e, 'list', l().boardId)
  const collapse = (e: MouseEvent) => { menu.value = null; if (isAdding()) adding.value = null; if (dropped() || shut() && missed(e)) return; fold(l(), !shut()) }
  const moving = () => d()?.kind === 'list' && d()!.id === id
  return (
    <Show when={shut()} fallback={
      <section class="list" data-lc={l().color} data-list={id} data-title={l().name} data-over={l().cardLimit > 0 && p.cards().length > l().cardLimit ? 'y' : 'n'} aria-label={l().name} style={moving() ? 'display:none' : ''}>
        <div class="lh" onPointerDown={down}>
          <Show when={isRenaming()} fallback={<button class="name" data-tip="Rename" onClick={() => { if (!dropped() && canEdit()) renaming.value = id }}><span>{l().name}</span></button>}>
            <Island of={() => h(Edit, { 'aria-label': 'List name', take: focus, value: untrack(l).name, save: (name: string) => updateList(id, { name }), done: () => { renaming.value = null } } as never)} />
          </Show>
          <span class="num" aria-label={l().cardLimit ? `${plural(p.cards().length, 'card')}, limit ${l().cardLimit}` : plural(p.cards().length, 'card')}>{l().cardLimit ? `${p.cards().length} of ${l().cardLimit}` : p.cards().length}</span>
          <Show when={saves().get(id)}>{(s) => <Island of={() => h(Mark, { state: s() })} />}</Show>
          <button class="ico fold" aria-label={`Collapse ${l().name}`} data-tip="Collapse" onClick={collapse}>{Fold()}</button>
          <button class="ico" aria-label={`Options for ${l().name}`} aria-expanded={menuOpen()} onClick={() => { menu.value = menuOpen() ? null : id }}>{Dots()}</button>
        </div>
        <Show when={menuOpen()}><Island of={() => h(ListMenu, { list: l(), index: p.index(), last: p.last(), collapse })} /></Show>
        <div class="cards">
          <For each={rows()}>{(row) => row === hole ? <div class="hole" style={`height:${drag.peek()?.h ?? 0}px`} /> : <Front of={each.get(row)![0]} />}</For>
          <Show when={isAdding()}><Island of={() => h(AddCard, { list: l(), gone: false })} /></Show>
        </div>
        <Side />
        <Show when={!isAdding()}><button class="item add" onClick={() => { adding.value = id }}>{More()}Add a card</button></Show>
      </section>}>
      <section class="list shut" data-lc={l().color} data-list={id} data-title={l().name} data-shut="y" style={moving() ? 'display:none' : ''}>
        <button class="open" onPointerDown={down} onClick={collapse} aria-label={`Expand ${l().name}`}><span>{p.cards().length}</span><span class="side"><span>{l().name}</span></span></button>
      </section>
    </Show>
  )
}

/** The scrollbar needs to be right beside what scrolls, so it can't be in an element of its own. */
function Side(p: { flat?: boolean }) {
  const at = document.createComment('') as unknown as HTMLElement
  onMount(() => {
    // Preact draws in what looks like a parent, but is only this place in the real one.
    const parent = at.parentNode!, place = { nodeType: 1, childNodes: [] as Node[], firstChild: null as Node | null, parentNode: parent, namespaceURI: 'http://www.w3.org/1999/xhtml', contains: () => true,
      insertBefore: (n: Node) => { parent.insertBefore(n, at); place.childNodes.push(n); place.firstChild = n; return n }, appendChild: (n: Node) => place.insertBefore(n), removeChild: (n: Node) => parent.removeChild(n) }
    preact(h(Bar, { flat: !!p.flat }), place as unknown as Element)
    onCleanup(() => preact(null, place as unknown as Element))
  })
  return at
}

function Board(p: { id: string }) {
  const b = use(shownBoard(p.id)), d = use(drag), o = use(over)
  const lists = createMemo(() => b()?.lists ?? []), by = createMemo(() => new Map(lists().map((l) => [l.id, l])))
  const ids = createMemo(() => {
    const up = d()?.kind === 'list' ? d()!.id : '', at = up ? o()?.index ?? -1 : -1, out: string[] = []
    let n = 0
    for (const l of lists()) { if (l.id !== up && at === n++) out.push(hole); out.push(l.id) }
    if (up && at >= n) out.push(hole)
    return out
  })
  const small = () => d()?.kind === 'card' && (o()?.index ?? 0) < 0
  return <>
    <main class="lists">
      <For each={ids()}>{(id) => {
        if (id === hole) return <div class="hole" style={`width:${drag.peek()!.w}px;height:${Math.min(drag.peek()!.h, 260)}px`} />
        let last = by().get(id)!
        const list = createMemo(() => last = by().get(id) ?? last), none: Card[] = []
        return <Column list={list} cards={createMemo(() => b()?.cards.get(id) ?? none)} index={createMemo(() => lists().indexOf(list()))} last={createMemo(() => lists().at(-1) === list())} />
      }}</For>
      <Island of={() => h(AddList, { board: p.id })} />
    </main>
    <Side flat />
    <Show when={d()}>{(d) => <div class={'ghost' + (small() ? ' small' : '')} ref={(el) => { ghost.el = el; onCleanup(() => { ghost.el = null }) }} style={`width:${d().w}px`}>{d().title}</div>}</Show>
  </>
}

export const mount = (el: HTMLElement, id: string) => render(() => <Board id={id} />, el)
