// The menu that filters a board, and the line with what it is filtered by. What a filter
// means is in filters.ts.
import { Check, SquareUserRound, UserRoundX, X } from 'lucide'
import { batch } from '@preact/signals'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { gets, refTo } from './actions'
import { later, today, written } from './due'
import { dueOf, every, fits, keyOf, parts, type Pick } from './filters'
import { still } from './glide'
import { calm, go, places, useLabels } from './label'
import { colorOf, join } from './labels'
import { filter, showing, staying } from './router'
import { loadBoard, mine, session, shownBoard, until, type ShownBoard } from './store'
import type { ActorRef, Card } from './types'
import { By, Close, Day, icon, Label, nameOf, plural, Pop, Seg } from './ui'

const Tick = icon(Check, 16, 2), Off = icon(X, 14, 2), Nobody = icon(UserRoundX, 18), Me = icon(SquareUserRound, 18)
const kinds = { label: 'Labels', person: 'Assigned to', due: 'Due' }, order = Object.keys(kinds), kind = (p: Pick) => parts(p)[0]

/* What fits */

const fit = (all: Pick[], c: Card, due: string) => fits(all, c, due, session.value.person?.id)
const cards = (b: ShownBoard) => b.lists.flatMap((l) => b.cards.get(l.id)!.map((c) => [c, dueOf(c, l.done, b.board.dueSoon)] as const))
const count = (b: ShownBoard, all: Pick[]) => cards(b).filter(([c, due]) => fit(all, c, due)).length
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
export function setFilter(id: string, all: Pick[]) {
  const sorted = all.filter((p) => p !== every).sort((a, b) => order.indexOf(kind(a)) - order.indexOf(kind(b)) || (kind(a) === 'label' ? a.toLowerCase().localeCompare(b.toLowerCase()) : 0))
  const next = filter.value = [...sorted, ...(all.includes(every) && kind(sorted[0] ?? '') === 'label' ? [every] : [])]
  clearTimeout(wait)
  const show = () => batch(() => { showing.value = filter.peek(); staying.value = [] })
  const row = document.querySelector<HTMLElement>('.lists')
  if (calm() || !row) return show()
  // Only what the board would show then.
  const stays = new Set<string>()
  batch(() => {
    const was = [showing.peek(), staying.peek()] as const
    showing.value = next; staying.value = []
    for (const cs of shownBoard(id).peek()?.seen.values() ?? []) for (const c of cs) stays.add(c.id);
    [showing.value, staying.value] = was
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
      go(was, lists, 280, '.card')
      lists.forEach((l, i) => { if (l.offsetHeight !== tall[i]) l.animate({ height: [tall[i] + 'px', l.offsetHeight + 'px'] }, { duration: 280, easing: 'cubic-bezier(.2, .8, .2, 1)' }) })
      clearTimeout(wait)
      wait = window.setTimeout(() => { delete row.dataset.moving }, 290)
    })
  }
  if (fades.size) wait = window.setTimeout(glide, 140)
  else glide()
}
const flip = (id: string, p: Pick) => setFilter(id, filter.peek().includes(p) ? filter.peek().filter((x) => x !== p) : [...filter.peek(), p])

/* How a pick looks */

/** Everyone on the board, with whoever is looking first, and whoever else has a card. */
function useWho(b: ShownBoard) {
  const me = session.value.person?.id, all = new Map<string, ActorRef>()
  for (const p of [...b.people].sort((x, y) => +(y.id === me) - +(x.id === me))) all.set(p.id, refTo(p))
  for (const [{ assignee: a }] of cards(b)) if (a && !all.has(keyOf(a))) all.set(keyOf(a), a)
  return all
}
const words = (p: Pick, who: ReturnType<typeof useWho>) => { const [k, v] = parts(p), a = who.get(v); return k === 'label' ? v.replace(':', ' ') : k === 'due' ? v === 'late' ? 'Late' : 'Soon' : v === 'nobody' ? 'Nobody' : v === 'me' ? 'Me' : a ? mine(a) ? a.name : nameOf(a) : 'Somebody else' }
/** What a pick means right now, where that changes by itself. Its word has a dashed line then. */
const means = (p: Pick, b: ShownBoard) => p === 'person=me' ? 'whoever is looking' : p === 'due=late' ? 'before today' : p === 'due=soon' ? 'until ' + written(later(today.value, b.board.dueSoon), { month: 'short', day: 'numeric' }) : ''
function Chip({ p, b, who, off }: { p: Pick; b: ShownBoard; who: ReturnType<typeof useWho>; off?: boolean }) {
  const [k, v] = parts(p), a = who.get(v), x = off && <Off />
  return k === 'label' ? <span class="lb" data-h={colorOf(b.board, v)}><Label l={v} bare />{x}</span>
    : <span class={'lb pl ' + v}>{k === 'due' ? <Day /> : v === 'me' ? <Me /> : a ? <By a={a} /> : <Nobody />}<span class={means(p, b) ? 'v dyn' : 'v'}>{words(p, who)}</span>{x}</span>
}

/* The menu under the button */

export function FilterMenu({ b, close }: { b: ShownBoard; close: () => void }) {
  const id = b.board.id, all = filter.value, who = useWho(b), known = useLabels(b)
  const [typed, type] = useState(''), [at, setAt] = useState(-1), box = useRef<HTMLInputElement>(null), list = useRef<HTMLDivElement>(null)
  useAll(b, true)
  // On a phone the keyboard would cover the choices.
  const back = () => { if (!matchMedia('(pointer: coarse)').matches) box.current!.focus({ preventScroll: true }) }
  useLayoutEffect(back, [])
  const of = (k: string) => all.filter((p) => kind(p) === k), low = typed.trim().toLowerCase()
  const groups = [
    [...new Set([...known.flatMap((x) => [...(x.bare ? [x.name] : []), ...x.values.map((v) => join(x.name, v))]).map((l) => 'label=' + l), ...of('label')])],
    [...new Set(['person=me', ...[...who.keys()].map((key) => 'person=' + key), 'person=nobody', ...of('person')])],
    ['due=late', 'due=soon'],
  ].map((g) => g.filter((p) => [words(p, who), kind(p) === 'label' ? parts(p)[1] : ''].some((t) => t.toLowerCase().includes(low))))
  const flat = groups.flat(), cur = at >= 0 ? Math.min(at, flat.length - 1) : low ? 0 : -1, both = all.includes(every)
  useLayoutEffect(() => { list.current!.querySelector('.cur')?.scrollIntoView({ block: 'nearest' }) }, [cur])
  return <Pop close={close} class="fpop">
    <div class="ffind"><input class="field" ref={box} aria-label="Find a label or person" placeholder="Find a label or person" maxLength={60} autocomplete="off" autocapitalize="off" role="combobox" aria-expanded="true" aria-controls="fps" aria-activedescendant={cur >= 0 ? 'fp' + cur : undefined} value={typed} onInput={(e) => { type(e.currentTarget.value); setAt(-1) }} onKeyDown={(e) => {
      const by = { ArrowDown: 1, ArrowUp: -1 }[e.key]
      if (e.isComposing) return
      if (by && flat.length) { e.preventDefault(); setAt((Math.max(cur, by < 0 ? 0 : -1) + by + flat.length) % flat.length) }
      if (e.key === 'Enter') { e.preventDefault(); if (flat[cur]) flip(id, flat[cur]) }
    }} /></div>
    <div class="fopts" id="fps" role="listbox" aria-label="Filter" aria-multiselectable ref={list}>{groups.map((g, i) => g.length > 0 && <div key={i} role="group" aria-label={Object.values(kinds)[i]}>
      <div class="fh"><p class="lab">{Object.values(kinds)[i]}</p>{!i && of('label').length > 1 && <Seg label="Cards with any or all of these labels" options={[{ id: 'any', label: 'Any' }, { id: 'all', label: 'All' }]} value={both ? 'all' : 'any'} pick={() => { flip(id, every); back() }} />}</div>
      {g.map((p) => {
        // With the other kinds, and with the other labels when a card needs them all.
        const on = all.includes(p), says = means(p, b), n = count(b, [...all.filter((x) => kind(x) !== kind(p) || both && !i), p]), j = flat.indexOf(p)
        return <button key={p} id={'fp' + j} type="button" tabIndex={-1} class={'item' + (j === cur ? ' cur' : '') + (n || on ? '' : ' zero')} role="option" aria-selected={on} aria-label={[words(p, who), says, plural(n, 'card')].filter(Boolean).join(', ')} onClick={() => { flip(id, p); back() }}><Chip p={p} b={b} who={who} />{says && <span class="whom">{says}</span>}<span class="hint">{n}</span><span class="end">{on && <Tick />}</span></button>
      })}
    </div>)}{!flat.length && <p class="hint">Nothing on this board has that name.</p>}</div>
    <div class="ffoot"><span class="hint" role="status">{sum(b)}</span><button type="button" class="link" disabled={!all.length} onClick={() => { setFilter(id, []); back() }}>Clear</button></div>
  </Pop>
}

/* The line under the bar */

export function FilterLine({ id }: { id: string }) {
  const b = shownBoard(id).value
  return b && !b.board.archivedAt ? <Line b={b} /> : null
}
const spots = (el: HTMLElement) => ({ tall: el.offsetHeight, at: places([el], '.fchip') })
function Line({ b }: { b: ShownBoard }) {
  const now = filter.value, last = useRef(now), key = now.join('\n'), box = useRef<HTMLDivElement>(null), was = useRef<{ key: string; at?: ReturnType<typeof spots> }>({ key })
  const id = b.board.id, who = useWho(b), on = now.length > 0
  useAll(b, on)
  // The old places are still there while this is drawn. What it slides shut with stays in it.
  if (was.current.key !== key) was.current = { key, ...(box.current && { at: spots(box.current) }) }
  if (on) last.current = now
  useLayoutEffect(() => {
    const el = box.current!, { at } = was.current, tall = el.offsetHeight
    // What had the focus is gone.
    if (at && el.contains(document.activeElement) && !on || document.activeElement === document.body && at) document.querySelector<HTMLElement>('.fb')?.focus({ preventScroll: true })
    if (!at || !on || calm()) return
    go(at.at, [el], 200, '.fchip')
    if (at.tall > 1 && at.tall !== tall) el.animate({ height: [at.tall + 'px', tall + 'px'] }, { duration: 180, easing: 'ease-out' })
  }, [key])
  const all = last.current, both = all.includes(every), groups: Pick[][] = []
  // What is joined means "or", and what stands apart means "and".
  for (const p of all) if (p !== every) { const g = groups.at(-1); if (g && kind(g[0]!) === kind(p) && !(both && kind(p) === 'label')) g.push(p); else groups.push([p]) }
  return <div class="unf frow" inert={!on} ref={box}><div><div class="fr">
    <div class="fchips" role="group" aria-label="Filter">{groups.map((g, i) => <div key={both ? g[0] : kind(g[0]!)} class="fu">{i > 0 && <span class="hint">and</span>}<div class="fgrp" role="group" aria-label={kinds[kind(g[0]!) as keyof typeof kinds]}>{g.map((p, j) => <button key={p} type="button" class="fchip" data-k={p} data-tip={p === 'person=me' ? 'Whoever is looking, now ' + session.value.person?.name : means(p, b) ? 'Now ' + means(p, b) : undefined} aria-label={`${j ? 'or ' : ''}${words(p, who)}, take it out of the filter`} onClick={() => flip(id, p)}><Chip p={p} b={b} who={who} off /></button>)}</div></div>)}</div>
    <div class="fends"><span class="hint" role="status"><span class="full">{sum(b)}</span><span class="brief">{sum(b, true)}</span></span><button type="button" class="ico" aria-label="Clear the filter" data-tip="Clear the filter" onClick={() => setFilter(id, [])}><Close size={18} /></button></div>
  </div></div></div>
}

/** What a new card gets, under the box for its title. */
export function Gets({ b }: { b: ShownBoard['board'] }) {
  const { labels, assignee } = gets(b.id), me = filter.value.includes('person=me')
  return labels.length || assignee ? <p class="gets"><span class="hint">It gets</span>{labels.map((l) => <Label key={l} l={l} color={colorOf(b, l)} />)}{assignee && <span class="lb pl">{me ? <Me /> : <By a={assignee} />}<span class="v">{me ? 'Me' : mine(assignee) ? assignee.name : nameOf(assignee)}</span></span>}</p> : null
}
