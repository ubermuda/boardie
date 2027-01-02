// Choosing the labels of a card, and the page with all those of a board.
import { Check, ListFilter, Tag as TagShape, X } from 'lucide'
import { signal } from '@preact/signals'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { call, get } from './api'
import { boxOf, Menu } from './cardmenu'
import { colorOf, join, peek, relabel, relabeled, sorted, split, type Color, type Relabel } from './labels'
import { setFilter } from './filter'
import { go as show } from './router'
import { boardPath, change, refilter, shownBoard, type ShownBoard } from './store'
import type { Board, Card, LabelInUse } from './types'
import { Down, Edit, icon, Label, plural, Plus, State } from './ui'

export const Tag = icon(TagShape)
const Tick = icon(Check, 16, 2), Off = icon(X), Only = icon(ListFilter)
const colors = ['red', 'orange', 'yellow', 'green', 'teal', 'blue', 'violet', 'pink', 'gray'] as const
export const calm = () => matchMedia('(prefers-reduced-motion: reduce)').matches
const low = (s: string) => s.toLowerCase(), base = (l: string) => split(l)[0], like = (a: string, b: string) => low(a) === low(b)
const clean = (s: string) => s.trim().replace(/\s+/g, ' ').replace(/\s*:\s*/, ':')

/** What the cards of a board have, as the server knows it: the older cards aren't here. */
const used = signal<{ board: string; all: LabelInUse[] } | null>(null)
const load = (board: string) => get<LabelInUse[]>(`/boards/${board}/labels`).then((all) => { used.value = { board, all } }, () => {})
/** By name, with their values. Also those that only just came. */
export function useLabels(b: ShownBoard, c?: Card) {
  const id = b.board.id, all = new Set([...(c ? [c] : []), ...[...b.cards.values()].flat()].flatMap((x) => x.labels ?? [])), known = used.value?.board === id ? used.value.all : []
  const mark = JSON.stringify([b.board.labels, [...all].sort()])
  useEffect(() => { const t = setTimeout(load, 150, id); return () => clearTimeout(t) }, [id, mark])
  for (const { name, values } of known) for (const v of values) all.add(join(name, v))
  return sorted([...new Set([...known.map((x) => x.name), ...[...all].map(base)])]).map((name) => {
    const values = [...all].flatMap((l) => base(l) === name && l !== name ? split(l)[1]! : []).sort((x, y) => x.localeCompare(y, undefined, { numeric: true }))
    return { name, values, /** Some card has it without a value. */ bare: all.has(name) || !values.length, cards: known.find((x) => x.name === name)?.cards }
  })
}

/* What can be done */

const save = (id: string, labels: string[], body: object, rest: Parameters<typeof change>[1] = []) => change('The label', [{ kind: 'card', id, set: { labels: labels.length ? sorted(labels) : undefined } }, ...rest], () => call('PATCH', '/cards/' + id, body), { at: 'labels:' + id })
/** Takes the place of another value of the same name. A new name gets a color that no other has. */
function add(b: Board, c: Card, l: string, names: string[]) {
  const all = b.labels.filter((x) => names.includes(x.name)), name = base(l)
  const color = (['blue', 'green', 'orange', 'pink', 'violet', 'teal', 'yellow', 'red'] as const).find((x) => !all.some((y) => y.color === x))
  return save(c.id, [...(c.labels ?? []).filter((x) => !like(base(x), name)), l], { addLabels: [l] }, color && !b.labels.some((x) => x.name === name) ? [{ kind: 'board', id: b.id, set: { labels: [...all, { name, color }] } }] : [])
}
const remove = (c: Card, l: string) => save(c.id, c.labels!.filter((x) => x !== l), { removeLabels: [l] })
function update(b: ShownBoard, { name, newName, ...set }: Relabel & { color?: Color }) {
  const { value } = set, { id, labels, views } = b.board, rename = { name, newName, ...set }
  // What the board is filtered by has the new name too.
  refilter(rename)
  const cards = [...b.cards.values()].flat().filter((c) => !set.color && relabeled(c, rename) !== c)
  if (!set.color && used.value?.board === id) used.value = { board: id, all: used.value.all.map((u) => u.name === name ? { ...u, name: newName, values: u.values.map((v) => v === value ? set.newValue! : v) } : u) }
  return change(set.color ? 'The color' : 'The new name', [{ kind: 'board', id, set: { labels: labels.map((x) => x.name === name ? { name: newName, color: set.color ?? x.color } : x), views: views.map((v) => ({ ...v, labels: v.labels.map((l) => relabel(l, rename)) })) } }, ...cards.map((c) => ({ kind: 'card', id: c.id, set: { labels: relabeled(c, rename).labels } }))],
    () => call('PATCH', `/boards/${id}/labels`, { name, ...set, ...(newName !== name && { newName }) })).then((ok) => { if (!ok) refilter({ name: newName, newName: name, value: set.newValue, newValue: value }); load(id); return ok })
}

/** The colors. With the mouse on one, the labels show it before it is chosen. */
function Colors({ b, name }: { b: ShownBoard; name: string }) {
  useEffect(() => () => { peek.value = null }, [])
  const now = b.board.labels.find((x) => x.name === name)?.color ?? 'gray'
  return <div class="hsws" role="group" aria-label={`Color of ${name}`} onPointerLeave={() => { peek.value = null }}>{colors.map((color) => <button key={color} type="button" class="hsw" data-h={color} aria-label={color} aria-pressed={color === now} onPointerEnter={(e) => { if (e.pointerType === 'mouse') peek.value = { name, color } }} onClick={() => { peek.value = null; if (color !== now) update(b, { name, newName: name, color }) }} />)}</div>
}

/* What glides: the children of some boxes, or `which` is in them, each to its new place in its box */

export const places = (boxes: Element[], which = ':scope > *') => new Map(boxes.flatMap((box, i) => {
  const b = box.getBoundingClientRect()
  return [...box.querySelectorAll<HTMLElement>(which)].map((el) => { const r = el.getBoundingClientRect(); return [i + (el.dataset.k ?? el.dataset.card ?? el.className.split(' ')[0]!), { el, r, x: r.x - b.x, y: r.y - b.y }] as const })
}))
export function go(was: ReturnType<typeof places>, boxes: Element[], duration: number, which?: string) {
  if (calm()) return
  const how = { duration, easing: 'cubic-bezier(.2, .8, .2, 1)' }
  for (const [key, { el, r, x, y }] of places(boxes, which)) {
    const o = was.get(key)
    if (r.bottom < 0 || r.y > innerHeight) continue
    if (!o) { el.animate({ opacity: [0, 1] }, how); continue }
    if (o.x !== x || o.y !== y) el.animate({ translate: [`${o.x - x}px ${o.y - y}px`, '0 0'] }, how)
    if (el.dataset.k && o.r.width !== r.width) el.animate({ width: [o.r.width + 'px', r.width + 'px'] }, how)
  }
}

/* In an open card */

interface Opened { el: HTMLElement; label?: string; text?: string; keys: boolean }

/** On the line under the title, next to the person and the date. */
export function Labels({ c, b, fixed }: { c: Card; b: ShownBoard; fixed: boolean }) {
  const all = c.labels ?? [], board = b.board, [open, setOpen] = useState<Opened | null>(null)
  const box = useRef<HTMLDivElement>(null), key = all.join('\n'), was = useRef<{ key: string; at?: ReturnType<typeof places> }>({ key })
  // The old places are still there while this is drawn.
  if (was.current.key !== key) was.current = { key, at: places(box.current ? [box.current] : []) }
  useLayoutEffect(() => { if (was.current.at && box.current) go(was.current.at, [box.current], 200) }, [key])
  if (fixed) return all.length ? <div class="labs">{all.map((l) => <Label key={base(l)} l={l} color={colorOf(board, l)} />)}</div> : null
  const show = (e: MouseEvent, label?: string) => setOpen({ el: e.currentTarget as HTMLElement, keys: !e.detail, ...(label && { label }) })
  const close = () => { const { el } = open!; setOpen(null); (el.isConnected ? el : box.current!.querySelector<HTMLElement>('.put'))?.focus({ preventScroll: true }) }
  const off = (l: string) => {
    close()
    const e = [...box.current!.children].find((x) => (x as HTMLElement).dataset.k === base(l))
    if (!e || calm()) return remove(c, l)
    const a = e.animate({ opacity: 0 }, { duration: 110, easing: 'ease-out', fill: 'forwards' }), end = () => { remove(c, l); a.cancel() }
    return a.finished.then(end, end)
  }
  const r = open && boxOf(open.el)
  // Its value can change meanwhile, and somebody else can take the label off.
  const label = open?.label && all.find((l) => base(l) === base(open.label!))
  return <div class="labs" ref={box}>
    {all.map((l) => <button key={base(l)} type="button" class="lb" data-k={base(l)} data-h={colorOf(board, l)} aria-label={`Label ${l.replace(':', ' ')}, change or remove`} aria-haspopup="menu" aria-expanded={label === l} onClick={(e) => show(e, l)}><Label l={l} bare /></button>)}
    <button type="button" class={all.length ? 'put plus' : 'put link soft'} data-k={all.length ? '+' : undefined} aria-label={all.length ? 'Add a label' : undefined} data-tip={all.length ? 'Add a label' : undefined} aria-haspopup="dialog" aria-expanded={!!open && !open.label} onClick={(e) => show(e)}>{all.length ? <Plus /> : <><Tag />Add a label</>}</button>
    <State id={'labels:' + c.id} />
    {r && (label || !open!.label) && <div key={label ?? '+'} class="veil" onClick={(e) => { if (e.target === e.currentTarget) close() }}>
      <Menu under={r} width={290} label={label ? 'Change this label' : 'Add a label'} take={label ? open!.keys || 'menu' : false} dialog={!label} close={close}>
        {label ? <Change c={c} b={b} l={label} close={close} off={() => off(label)} other={() => setOpen({ el: open!.el, keys: true, text: base(label) + ':' })} /> : <Choose c={c} b={b} start={open!.text ?? ''} below={r.bottom} off={(l) => { remove(c, l) }} close={close} />}
      </Menu>
    </div>}
  </div>
}

/** A box to type in, with the labels of the board under it. It stays open for the next one. */
function Choose({ c, b, start, below, off, close }: { c: Card; b: ShownBoard; start: string; below: number; off: (l: string) => void; close: () => void }) {
  const known = useLabels(b, c), names = known.map((x) => x.name), has = c.labels ?? []
  const [typed, type] = useState(start), [at, setAt] = useState(-1), box = useRef<HTMLInputElement>(null), list = useRef<HTMLDivElement>(null)
  useLayoutEffect(() => { const el = box.current!; el.focus({ preventScroll: true }); el.setSelectionRange(start.length, start.length) }, [])
  const text = clean(typed), [name, value] = split(text), plus = !!value?.includes('+')
  const pick = (l: string) => { has.includes(l) ? off(l) : add(b.board, c, l, names); type(''); setAt(-1); box.current!.focus({ preventScroll: true }) }
  const options = known.flatMap((x) => [...(x.bare ? [x.name] : []), ...x.values.map((v) => join(x.name, v))]).filter((l) => low(l).includes(low(text))).map((l) => {
    const old = has.includes(l) ? undefined : has.find((x) => base(x) === base(l)), [, v] = split(old ?? '')
    return { l, color: colorOf(b.board, l), on: has.includes(l), note: old && (v ? 'replaces ' + v : 'adds a value'), fresh: false }
  })
  if (name && value !== '' && !plus && !known.some((x) => like(text, x.name) && x.bare || x.values.some((v) => like(text, join(x.name, v))))) {
    // A name that is there is written the same again.
    const l = join(names.find((n) => like(n, name)) ?? name, value)
    options.push({ l, color: colorOf(b.board, l), on: false, note: 'new label', fresh: true })
  }
  const cur = at >= 0 ? Math.min(at, options.length - 1) : text ? 0 : -1
  useLayoutEffect(() => { list.current?.children[cur]?.scrollIntoView({ block: 'nearest' }) }, [cur])
  return <div class="adds" style={`--y:${below}px`}>
    <input class="field" ref={box} aria-label="Label" placeholder="bug, or milestone:beta" maxLength={60} autocomplete="off" autocapitalize="off" role="combobox" aria-expanded="true" aria-controls="lbs" aria-activedescendant={cur >= 0 ? 'lb' + cur : undefined} value={typed} onInput={(e) => { type(e.currentTarget.value); setAt(-1) }} onKeyDown={(e) => {
      const by = { ArrowDown: 1, ArrowUp: -1 }[e.key]
      if (e.isComposing) return
      if (by && options.length) { e.preventDefault(); setAt((Math.max(cur, by < 0 ? 0 : -1) + by + options.length) % options.length) }
      if (e.key === 'Enter') { e.preventDefault(); if (options[cur]) pick(options[cur].l) }
      if (e.key === 'Tab') { e.preventDefault(); close() }
    }} />
    {value === '' && name && !options.length && <p class="hint" role="status">Now type a value for {name}</p>}
    {plus && <p class="hint" role="status">A value can’t have a +</p>}
    <div class="opts" id="lbs" role="listbox" aria-label="Labels" aria-multiselectable ref={list}>{options.map((o, i) => <button key={o.l} id={'lb' + i} type="button" tabIndex={-1} class={i === cur ? 'item cur' : 'item'} role="option" aria-selected={o.on} onClick={() => pick(o.l)}>{o.fresh && <Plus />}<Label l={o.l} color={o.color} />{o.note && <span class="hint">{o.note}</span>}{o.on && <span class="end"><Tick /></span>}</button>)}</div>
  </div>
}

/** What a click on a label opens. */
function Change({ c, b, l, close, off, other }: { c: Card; b: ShownBoard; l: string; close: () => void; off: () => void; other: () => void }) {
  const all = useLabels(b, c), [name, value] = split(l), known = all.find((x) => x.name === name), values = known?.values ?? []
  const item = (v: string | undefined) => <button key={v ?? ''} type="button" class="item" role="menuitemradio" aria-checked={v === value} data-first={v === value ? '' : undefined} onClick={() => { close(); if (v !== value) add(b.board, c, join(name, v), all.map((x) => x.name)) }}><span class="cut">{v ?? 'No value'}</span>{v === value && <span class="end"><Tick /></span>}</button>
  return <div class="edits">
    <p class="lab why">{name}</p>
    {values.length > 0 && known!.bare && item(undefined)}{values.map(item)}
    <button type="button" class="item" role="menuitem" onClick={other}><Plus />{values.length ? 'Another value' : 'Add a value'}</button>
    <hr /><p class="lab why">Color</p><Colors b={b} name={name} /><p class="hint why">For every {name} on this board.</p>
    <hr /><button type="button" class="item" role="menuitem" onClick={() => { close(); setFilter(['label=' + l], true); show(boardPath(b.board.id)) }}><Only />Show only these cards</button>
    <button type="button" class="item" role="menuitem" onClick={off}><Off />Remove label</button>
  </div>
}

/* In the settings of a board */

/** Every name, with its color, and a new name for it or for one of its values. */
export function BoardLabels({ id }: { id: string }) {
  const b = shownBoard(id).value!, all = useLabels(b), [open, setOpen] = useState(''), [wrong, setWrong] = useState('')
  const rename = (x: Relabel, kind: string, to: string, taken: boolean) => {
    const no = kind === 'name' && to.includes(':') ? 'A name can’t have a colon.' : kind === 'value' && to.includes('+') ? 'A value can’t have a +.' : taken ? `There already is a ${kind === 'name' ? 'label' : 'value'} “${to}”.` : ''
    setWrong(no)
    if (no) return Promise.resolve(false)
    setOpen(x.newName)
    return update(b, x).then((ok) => { if (!ok) setOpen(x.name); return ok })
  }
  return <div class="lbp">
    {!all.length && <p class="hint">No card has a label yet. Open a card to add one.</p>}
    {all.map(({ name, cards, values }) => {
      const on = open === name
      return <div key={name}>
        <button type="button" class="item lrow" aria-expanded={on} onClick={() => { setOpen(on ? '' : name); setWrong('') }}><Label l={name} color={colorOf(b.board, name)} /><span class="hint">{cards !== undefined && plural(cards, 'card')}</span><Down /></button>
        <div class="unf" inert={!on}><div>
          <Colors b={b} name={name} />
          <div class="nms" onInput={() => setWrong('')}>
            <label for={'ln' + name}>Name</label>
            <Edit id={'ln' + name} held={`ln:${id}:${name}`} value={name} maxLength={60} autocomplete="off" save={(to) => { const t = clean(to); return rename({ name, newName: t }, 'name', t, all.some((x) => x.name !== name && like(x.name, t))) }} />
            {values.length > 0 && <><span>Values</span><div class="vs">{values.map((v) => <Edit key={v} aria-label={`Value ${v}`} held={`lv:${id}:${name}:${v}`} value={v} maxLength={60} autocomplete="off" save={(to) => { const t = to.trim().replace(/\s+/g, ' '); return rename({ name, newName: name, value: v, newValue: t }, 'value', t, values.some((x) => x !== v && like(x, t))) }} />)}</div></>}
            {on && wrong ? <p class="hint bad" role="alert">{wrong}</p> : <p class="hint">A new name changes {cards === 1 ? 'the card that has it' : 'every card that has it'}.</p>}
          </div>
        </div></div>
      </div>
    })}
    {all.length > 0 && <p class="hint end">Everyone on this board sees the same labels and colors.</p>}
  </div>
}

/** Call it before something on the front of cards gets another place, and they glide there. */
export function glide() {
  const all = () => [...document.querySelectorAll('.try, .try .card, .cards, .cards > .card')], was = places(all())
  requestAnimationFrame(() => go(was, all(), 240))
}
