// The menu that filters a board, and the line with what it is filtered by. What a filter
// means is in filters.ts.
import { Check, Save, Undo2 } from 'lucide'
import { batch, signal } from '@preact/signals'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { gets, refTo } from './actions'
import { Mark } from './boards'
import { boxOf, Menu } from './cardmenu'
import { Chip, Glass, groups as grouped, kind, type Known, Me, means, New, tip, words } from './chips'
import { dueOf, every, fits, hits, keyOf, parts, type Pick, picksOf, place, same } from './filters'
import { still } from './glide'
import { calm, go as glideTo, places, useLabels } from './label'
import { colorOf, join } from './labels'
import { go, inView, old, own, sift, staying } from './router'
import { boardPath, changes, filter, here, loadBoard, mine, openView, role, session, showing, shownBoard, until, viewPath, type ShownBoard } from './store'
import { need } from './texts'
import type { ActorRef, Card } from './types'
import { By, Close, Down, icon, Label, nameOf, plural, Pop, Seg } from './ui'
import { createView, saveView, taken } from './views'

const Tick = icon(Check, 16, 2), Keep = icon(Save), Undo = icon(Undo2)
const kinds = { label: 'Labels', person: 'Assigned to', due: 'Due', text: 'Words' }, order = Object.keys(kinds)

/* What fits */

const fit = (all: Pick[], c: Card, due: string) => fits(all, c, due, session.value.person?.id)
const cards = (b: ShownBoard) => b.lists.flatMap((l) => b.cards.get(l.id)!.map((c) => [c, dueOf(c, l.done, b.board.dueSoon)] as const))
export const count = (b: ShownBoard, all: Pick[]) => cards(b).filter(([c, due]) => fit(all, c, due)).length
const sum = (b: ShownBoard, short = false) => {
  const all = cards(b), n = all.filter(([c, due]) => staying.value.includes(c.id) || fit(filter.value, c, due)).length
  return !filter.value.length ? plural(all.length, 'card') : n ? `${n} of ${all.length}${short ? '' : ' cards'}` : 'No cards match'
}
/** The older cards of a list are only here once somebody asks for them. */
function useAll(b: ShownBoard, on: boolean) {
  const lacks = on && [...b.counts.values()].some((c) => c.away > 0)
  useEffect(() => { if (lacks) until(() => loadBoard(b.board.id, true, true)) }, [lacks])
}

/* Changing it */

let wait = 0
const fades = new Map<string, Animation>()
/** What no longer fits fades out first. Then the others glide to their places, and what is back fades in. */
sift.to = (change) => {
  clearTimeout(wait)
  const row = document.querySelector<HTMLElement>('.lists'), was = showing.peek(), kept = staying.peek(), stays = new Set<string>()
  const show = () => batch(() => { old.value = undefined; staying.value = [] })
  if (calm() || !row) return batch(() => { change(); show() })
  batch(() => {
    change(); show()
    // Only what the board would show then.
    for (const cs of shownBoard(here.peek().board ?? '').peek()?.seen.values() ?? []) for (const c of cs) stays.add(c.id)
    old.value = was; staying.value = kept
  })
  for (const [card, a] of fades) if (stays.has(card)) { a.cancel(); fades.delete(card) }
  for (const el of row.querySelectorAll<HTMLElement>('.card[data-card]')) {
    const card = el.dataset.card!
    if (!stays.has(card) && !fades.has(card)) fades.set(card, el.animate({ opacity: 0 }, { duration: 140, easing: 'ease-out', fill: 'forwards' }))
  }
  const glide = () => {
    const lists = [...row.querySelectorAll<HTMLElement>('.list[data-list]')], was = places(lists, '.card'), tall = lists.map((l) => l.offsetHeight)
    still.on = true
    row.dataset.moving = ''
    show()
    requestAnimationFrame(() => {
      still.on = false
      for (const a of fades.values()) a.cancel()
      fades.clear()
      glideTo(was, lists, 280, '.card')
      lists.forEach((l, i) => { if (l.offsetHeight !== tall[i]) l.animate({ height: [tall[i] + 'px', l.offsetHeight + 'px'] }, { duration: 280, easing: 'cubic-bezier(.2, .8, .2, 1)' }) })
      clearTimeout(wait)
      wait = window.setTimeout(() => { delete row.dataset.moving }, 290)
    })
  }
  if (fades.size) wait = window.setTimeout(glide, 140)
  else glide()
}
/** In the view that is open, or on the whole board. */
export const setFilter = (all: Pick[], whole?: boolean) => sift.to(() => {
  const sorted = all.filter((p) => p !== every).sort((a, b) => order.indexOf(kind(a)) - order.indexOf(kind(b)) || (kind(a) === 'label' ? a.toLowerCase().localeCompare(b.toLowerCase()) : 0))
  const next = [...sorted, ...(all.includes(every) && kind(sorted[0] ?? '') === 'label' ? [every] : [])]
  if (whole) inView.value = undefined
  const v = openView.peek()
  own.value = v ? same(next, picksOf(v)) ? undefined : next : next.length ? next : undefined
})
const flip = (p: Pick) => setFilter(filter.peek().includes(p) ? filter.peek().filter((x) => x !== p) : [...filter.peek(), p])

/** Everyone on the board, with whoever is looking first, and whoever else has a card. */
function useKnown(b: ShownBoard): Known {
  const me = session.value.person?.id, who = new Map<string, ActorRef>()
  for (const p of [...b.people].sort((x, y) => +(y.id === me) - +(x.id === me))) who.set(p.id, refTo(p))
  for (const [{ assignee: a }] of cards(b)) if (a && !who.has(keyOf(a))) who.set(keyOf(a), a)
  return { who, color: (l) => colorOf(b.board, l), soon: b.board.dueSoon }
}

/* The menu under the button */

export function FilterMenu({ b, close }: { b: ShownBoard; close: () => void }) {
  const id = b.board.id, all = filter.value, about = useKnown(b), known = useLabels(b)
  const [typed, type] = useState(''), [at, setAt] = useState(-1), [naming, setNaming] = useState(false), box = useRef<HTMLInputElement>(null), list = useRef<HTMLDivElement>(null), top = useRef(0)
  useAll(b, true)
  // On a phone the keyboard would cover the choices.
  const back = () => { if (!matchMedia('(pointer: coarse)').matches) box.current!.focus({ preventScroll: true }) }
  // The list stays where it was, also on the picture of it that slides out.
  useLayoutEffect(() => {
    const el = naming ? document.querySelector('.fpop [inert] .fopts') : list.current
    if (el) el.scrollTop = top.current
    if (!naming) back()
  }, [naming])
  const of = (k: string) => all.filter((p) => kind(p) === k), op = /^\s*(label|assignee|due):/i.exec(typed), only = op && order[['label', 'assignee', 'due'].indexOf(op[1]!.toLowerCase())], text = typed.slice(op?.[0].length ?? 0).trim().replace(/\s+/g, ' '), low = text.toLowerCase()
  const groups = [
    [...new Set([...known.flatMap((x) => [...(x.bare ? [x.name] : []), ...x.values.map((v) => join(x.name, v))]).map((l) => 'label=' + l), ...of('label')])],
    [...new Set(['person=me', ...[...about.who.keys()].map((key) => 'person=' + key), 'person=nobody', ...of('person')])],
    ['due=late', 'due=soon'],
  ].map((g, i) => g.filter((p) => (!only || only === order[i]) && [words(p, about), kind(p) === 'label' ? parts(p)[1] : ''].some((t) => t.toLowerCase().includes(low))))
  const has = !only && text && 'text=' + text, counted = has && hits.value.has(place(id, text))
  // Only the server knows all texts.
  useEffect(() => { if (!has || counted) return; const t = setTimeout(need, 150, id, text); return () => clearTimeout(t) }, [has, counted])
  const named = b.board.views.map((v) => v.text).join('\n')
  useEffect(() => { for (const v of b.board.views) if (v.text) need(id, v.text) }, [named])
  const views = only ? [] : b.board.views.filter((v) => v.name.toLowerCase().includes(low)).map((v) => 'view=' + v.id), open = !changes.value && openView.value?.id
  const flat = [...views, ...groups.flat(), ...(has ? [has] : [])], cur = at >= 0 ? Math.min(at, flat.length - 1) : low ? 0 : -1, both = all.includes(every)
  useLayoutEffect(() => { list.current?.querySelector('.cur')?.scrollIntoView({ block: 'nearest' }) }, [cur])
  const finds = 'Find a label, person, or words'
  return <Pop close={close} class="fpop" page={naming}>{naming ? <Name b={b} back={() => setNaming(false)} close={() => { close(); document.querySelector<HTMLElement>('.fb')?.focus({ preventScroll: true }) }} /> : <>
    <div class="ffind"><input class="field" ref={box} aria-label={finds} placeholder={finds} maxLength={60} autocomplete="off" autocapitalize="off" role="combobox" aria-expanded="true" aria-controls="fps" aria-activedescendant={cur >= 0 ? 'fp' + cur : undefined} value={typed} onInput={(e) => { type(e.currentTarget.value); setAt(-1) }} onKeyDown={(e) => {
      const by = { ArrowDown: 1, ArrowUp: -1 }[e.key]
      if (e.isComposing) return
      if (by && flat.length) { e.preventDefault(); setAt((Math.max(cur, by < 0 ? 0 : -1) + by + flat.length) % flat.length) }
      if (e.key === 'Enter') { e.preventDefault(); if (flat[cur]) document.getElementById('fp' + cur)!.click() }
    }} /></div>
    <div class="fopts" id="fps" role="listbox" aria-label="Filter" aria-multiselectable ref={list}>{views.length > 0 && <div role="group" aria-label="Views"><div class="fh"><p class="lab">Views</p></div>{views.map((key, j) => {
      const v = b.board.views.find((v) => 'view=' + v.id === key)!, on = v.id === open, n = count(b, picksOf(v))
      return <button key={key} id={'fp' + j} type="button" tabIndex={-1} class={'item' + (j === cur ? ' cur' : '')} role="option" aria-selected={on} aria-label={`${v.name}, ${plural(n, 'card')}`} onClick={() => { close(); go(on ? boardPath(id) : viewPath(id, v)) }}><Mark /><span class="cut">{v.name}</span><span class="hint">{n}</span><span class="end">{on && <Tick />}</span></button>
    })}</div>}{groups.map((g, i) => g.length > 0 && <div key={i} role="group" aria-label={Object.values(kinds)[i]}>
      <div class="fh"><p class="lab">{Object.values(kinds)[i]}</p>{!i && of('label').length > 1 && <Seg label="Cards with any or all of these labels" options={[{ id: 'any', label: 'Any' }, { id: 'all', label: 'All' }]} value={both ? 'all' : 'any'} pick={() => { flip(every); back() }} />}</div>
      {g.map((p) => {
        // With the other kinds, and with the other labels when a card needs them all.
        const on = all.includes(p), says = means(p, about), n = count(b, [...all.filter((x) => kind(x) !== kind(p) || both && !i), p]), j = flat.indexOf(p)
        return <button key={p} id={'fp' + j} type="button" tabIndex={-1} class={'item' + (j === cur ? ' cur' : '') + (n || on ? '' : ' zero')} role="option" aria-selected={on} aria-label={[words(p, about), says, plural(n, 'card')].filter(Boolean).join(', ')} onClick={() => { flip(p); back() }}><Chip p={p} known={about} />{says && <span class="whom">{says}</span>}<span class="hint">{n}</span><span class="end">{on && <Tick />}</span></button>
      })}
    </div>)}{has && <div role="group" aria-label="Words"><button id={'fp' + (flat.length - 1)} type="button" tabIndex={-1} class={'item apart' + (cur === flat.length - 1 ? ' cur' : '')} role="option" aria-selected={all.includes(has)} onClick={() => { need(id, text); setFilter([...all.filter((p) => kind(p) !== 'text'), has]); type(''); setAt(-1); back() }}><Glass /><span class="cut">Cards with “{text}”</span>{counted && <span class="hint">{count(b, [...all.filter((p) => kind(p) !== 'text'), has])}</span>}<span class="end" /></button></div>}{!flat.length && <p class="hint">Nothing on this board has that name.</p>}</div>
    {role.value !== 'read' && <div class="unf fsave" inert={!changes.value || !all.length}><div><button type="button" class="item" onClick={() => { top.current = list.current!.scrollTop; setNaming(true) }}><New /><span class="cut">Create view</span></button></div></div>}
    <div class="ffoot"><span class="hint" role="status">{sum(b)}</span><button type="button" class="link" disabled={!all.length} onClick={() => { go(boardPath(id)); back() }}>Clear</button></div>
  </>}</Pop>
}

/* The line under the bar */

export function FilterLine({ id }: { id: string }) {
  const b = shownBoard(id).value
  return b && !b.board.archivedAt ? <Line b={b} /> : null
}
const spots = (el: HTMLElement) => ({ tall: el.offsetHeight, at: places([el], '.fchip') })
function Line({ b }: { b: ShownBoard }) {
  const now = filter.value, last = useRef(now), key = now.join('\n'), box = useRef<HTMLDivElement>(null), was = useRef<{ key: string; at?: ReturnType<typeof spots> }>({ key })
  const id = b.board.id, about = useKnown(b), on = !!changes.value
  useAll(b, now.length > 0)
  // The old places are still there while this is drawn. What it slides shut with stays in it.
  if (was.current.key !== key) was.current = { key, ...(box.current && { at: spots(box.current) }) }
  if (on) last.current = now
  useLayoutEffect(() => {
    const el = box.current!, { at } = was.current, tall = el.offsetHeight
    // What had the focus is gone.
    if (at && el.contains(document.activeElement) && !on || document.activeElement === document.body && at && (on || at.tall > 1)) document.querySelector<HTMLElement>('.fb')?.focus({ preventScroll: true })
    if (!at || !on || calm()) return
    glideTo(at.at, [el], 200, '.fchip')
    if (at.tall > 1 && at.tall !== tall) el.animate({ height: [at.tall + 'px', tall + 'px'] }, { duration: 180, easing: 'ease-out' })
  }, [key])
  const all = last.current, both = all.includes(every)
  // What is joined means "or", and what stands apart means "and".
  return <div class="unf frow" inert={!on} ref={box}><div><div class="fr">
    <div class="fchips" role="group" aria-label="Filter">{grouped(all, both).map((g, i) => <div key={both ? g[0] : kind(g[0]!)} class="fu">{i > 0 && <span class="hint">and</span>}<div class="fgrp" role="group" aria-label={kinds[kind(g[0]!) as keyof typeof kinds]}>{g.map((p, j) => <button key={p} type="button" class="fchip" data-k={p} data-tip={tip(p, about)} aria-label={`${j ? 'or ' : ''}${words(p, about)}, take it out of the filter`} onClick={() => flip(p)}><Chip p={p} known={about} off /></button>)}</div></div>)}</div>
    <div class="fends"><Count b={b} /><button type="button" class="ico" aria-label="Clear the filter" data-tip="Clear the filter" onClick={() => go(boardPath(id))}><Close size={18} /></button></div>
  </div></div></div>
}

/** Whether the count asks for the name of a new view, once it is there. On a phone, search can want that. */
export const naming = signal(false)
/** How many cards fit. A click on it has what can be done with the filter: saving it, and taking back what was changed in a view. */
function Count({ b }: { b: ShownBoard }) {
  const [open, setOpen] = useState<{ keys: boolean } | null>(null), [called, setCalled] = useState(false), el = useRef<HTMLButtonElement>(null)
  useEffect(() => { if (naming.value && filter.value.length) { naming.value = false; setOpen({ keys: false }); setCalled(true) } }, [naming.value, filter.value])
  const v = openView.value, dirty = !!changes.value, on = filter.value.length > 0
  const text = <span role="status"><span class="full">{sum(b)}</span><span class="brief">{sum(b, true)}</span></span>
  if (role.value === 'read') return <span class="hint">{text}</span>
  const close = () => { setOpen(null); setCalled(false); el.current?.focus({ preventScroll: true }) }, item = (Icon: typeof Keep, name: string, act: () => void, off: boolean) => <button type="button" class="item" role="menuitem" disabled={off} onClick={act}><Icon /><span class="cut">{name}</span></button>
  return <><button type="button" class="link fct" ref={el} aria-haspopup="menu" aria-expanded={!!open} data-tip="Save as a view" onClick={(e) => setOpen({ keys: !e.detail })}>{text}<Down /></button>
    {open && <div class="veil" onClick={(e) => { if (e.target === e.currentTarget) close() }}><Menu under={boxOf(el.current!)} width={262} page={called} dialog={called} label={called ? 'Create view' : 'Views'} take={!called && (open.keys || 'menu')} close={close}>
      {called ? <Name b={b} back={() => setCalled(false)} close={close} /> : <>
        {item(Keep, v ? `Save to ${v.name}` : 'Save', () => { close(); saveView() }, !v || !dirty || !on)}
        {item(New, 'Create view', () => setCalled(true), !on)}
        {item(Undo, 'Undo changes', () => { close(); go(viewPath(b.board.id, v!)) }, !v || !dirty)}
      </>}
    </Menu></div>}</>
}
/** Gives a new view its name, which starts with what the filter has. */
function Name({ b, back, close }: { b: ShownBoard; back: () => void; close: () => void }) {
  const about = useKnown(b), idea = filter.value.filter((p) => p !== every).map((p) => words(p, about)).join(', ')
  const fits = idea.length <= 40 && !taken(b.board.id, idea), [name, set] = useState(fits ? idea.charAt(0).toUpperCase() + idea.slice(1) : ''), [wrong, setWrong] = useState(''), box = useRef<HTMLInputElement>(null)
  useLayoutEffect(() => { box.current!.focus({ preventScroll: true }); box.current!.select() }, [])
  return <form class="vnew" data-esc onSubmit={(e) => { e.preventDefault(); const no = taken(b.board.id, name); setWrong(no); if (!no && name.trim()) { close(); createView(name.trim()) } }} onKeyDown={(e) => { if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); back() } }}>
    <label class="l" for="vn">View name</label><input class="field" id="vn" ref={box} maxLength={60} autocomplete="off" aria-invalid={!!wrong} value={name} onInput={(e) => { set(e.currentTarget.value); setWrong('') }} />
    {wrong && <p class="hint bad" role="alert">{wrong}</p>}<p class="hint">Everyone on this board sees it.</p>
    <div class="acts"><button class="btn sm" type="submit" disabled={!name.trim()}>Create view</button><button class="btn sm sec" type="button" onClick={back}>Cancel</button></div>
  </form>
}

/** What a new card gets, under the box for its title. */
export function Gets({ b }: { b: ShownBoard['board'] }) {
  const { labels, assignee } = gets(b.id), me = filter.value.includes('person=me')
  return labels.length || assignee ? <p class="gets"><span class="hint">It gets</span>{labels.map((l) => <Label key={l} l={l} color={colorOf(b, l)} />)}{assignee && <span class="lb pl">{me ? <Me /> : <By a={assignee} />}<span class="v">{me ? 'Me' : mine(assignee) ? assignee.name : nameOf(assignee)}</span></span>}</p> : null
}
