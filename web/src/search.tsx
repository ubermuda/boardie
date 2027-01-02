// Search on all boards, and on a phone also the filter of a board. What it narrows by can become that filter. It
// stays while a card from it is open, so closing that leads back to it. typed.ts reads what is typed.
import { Archive, Check as Yes, Search as Glass } from 'lucide'
import { batch, computed, signal } from '@preact/signals'
import type { ComponentChildren } from 'preact'
import { useEffect, useLayoutEffect, useRef } from 'preact/hooks'
import { refTo } from './actions'
import { ApiError, get } from './api'
import { Mark } from './boards'
import { Chip, groups, kind, type Known, means, New, tip, words as called } from './chips'
import { today } from './due'
import { count, naming, setFilter } from './filter'
import { every, fits, keyOf, parts as split, type Pick, picksOf, same } from './filters'
import { colorOf, split as halves } from './labels'
import { go, path } from './router'
import { boardPath, expectCard, filter, here, openView, session, shownBoard, shownBoards, until, viewPath, watchBoards } from './store'
import { need } from './texts'
import { opened } from './pull'
import { phone } from './theme'
import { begins, type Op, ops, read, type Value, type Values, withOp } from './typed'
import type { ActorRef, AlikeCards, Found, FoundCard } from './types'
import { parts } from './words'
import { By, Check, Close, icon, nameOf, plural, Seg, Text } from './ui'

const Look = icon(Glass, 20), Box = icon(Archive), Tick = icon(Yes, 15, 2)
const low = (s: string) => s.toLowerCase()

/* What is asked. It outlives the window: opening it again continues with the last words. On a phone it starts with the filter of the board. */

const text = signal(''), picks = signal<Pick[]>([]), old = signal(false)
/** What the arrows are on: a card, by its ID, or the button above them, and the number of a value while those show. */
const at = signal(''), row = signal(0)
/** The board that it was opened on. */
const home = signal<string>()
/** How many cards there are of each kind: of all, and of those with the words. */
const all = signal<Found | null>(null), counted = signal<{ words: string; counts: AlikeCards[] } | null>(null)
const answer = signal<{ to: string; words: string; picked: boolean; found: Found; old: FoundCard[]; problem?: string } | null>(null)
const waits = signal(false)

/* What there is to pick from */

const boards = computed(() => { const b = shownBoards.value ?? [], h = home.value; return [...b.filter((x) => x.id === h), ...b.filter((x) => x.id !== h)] })
/** The labels of a board, or of all. What two boards write in different ways is one label. A name with several values is one, too. */
const labelsOn = (on?: string) => {
  const out = new Map<string, string>(), values = new Map<string, Set<string>>(), cards = all.value?.counts?.filter((c) => !on || c.boardId === on) ?? []
  for (const c of [...cards.filter((c) => c.boardId === home.value), ...cards]) for (const l of c.labels ?? []) {
    if (!out.has(low(l))) out.set(low(l), l)
    const [name, v] = halves(l)
    if (v !== undefined) values.set(name, (values.get(name) ?? new Set()).add(low(v)))
  }
  for (const [name, v] of values) if (v.size > 1 && !out.has(low(name))) out.set(low(name), name)
  return [...out.values()].sort((a, b) => a.localeCompare(b, undefined, { numeric: true }))
}
const known = computed((): Known => {
  const me = session.value.person?.id, who = new Map<string, ActorRef>(), soon = new Set(boards.value.map((b) => b.dueSoon)), open = shownBoard(home.value ?? '').value?.board
  for (const p of boards.value.flatMap((b) => b.people).sort((a, b) => +(b.id === me) - +(a.id === me))) who.set(p.id, refTo(p))
  for (const a of all.value?.assignees ?? []) if (!who.has(keyOf(a))) who.set(keyOf(a), a)
  const color = (l: string) => { const [name] = halves(l), is = (x: { name: string }) => low(x.name) === low(name), own = open?.labels.find(is); return own ? colorOf(open!, own.name) : all.value?.labels?.find(is)?.color ?? 'gray' }
  return { who, color, soon: soon.size === 1 ? [...soon][0] : undefined, boards: boards.value }
})
const values = computed((): Values => {
  const k = known.value
  return {
    label: labelsOn().map((l) => ({ p: 'label=' + l, names: [l], also: [halves(l)[0]] })),
    assignee: [{ p: 'person=me', names: ['@me'] }, ...[...k.who].map(([id, a]): Value => ({ p: 'person=' + id, names: [...new Set([called('person=' + id, k), a.name])], also: [a.name.split(' ')[0]!] })), { p: 'person=nobody', names: ['nobody'] }],
    due: [{ p: 'due=late', names: ['late'] }, { p: 'due=soon', names: ['soon'] }],
    board: boards.value.map((b) => ({ p: 'board=' + b.id, names: [b.name, b.code] })),
  }
})
const order = ['board', 'label', 'person', 'due']
const sorted = (p: Pick[]) => [...new Set(p)].sort((a, b) => order.indexOf(kind(a)) - order.indexOf(kind(b)) || (kind(a) === 'label' ? low(a).localeCompare(low(b)) : 0))
const typed = computed(() => read(text.value, values.value))
/** With the value that is being typed, once it is whole. */
const sel = computed(() => sorted([...picks.value, ...typed.value.live?.picks ?? []]))

/* Which cards fit */

/** How many cards with the words fit. The server only says how many are the same, so a pick needs no request. */
function sum(by: Pick[]) {
  const on = by.filter((p) => kind(p) === 'board').map((p) => split(p)[1]), rest = by.filter((p) => kind(p) !== 'board').map((p) => p.startsWith('label=') ? low(p) : p)
  return (counted.value?.counts ?? []).reduce((n, c) => n + (!(on.length && !on.includes(c.boardId)) && fits(rest, { labels: c.labels?.map(low), assignee: c.assignee ? { agentId: c.assignee } : undefined } as FoundCard, c.due ?? '', session.value.person?.id) ? c.cards : 0), 0)
}
/** How many a pick would leave, with what is picked of other kinds, and with other labels when a card needs them all. */
const left = (p: Pick, on?: string) => sum([...picks.value.filter((x) => kind(x) !== kind(p) && !(on && kind(x) === 'board') || kind(p) === 'label' && picks.value.includes(every) && kind(x) === 'label'), p, ...(on ? ['board=' + on] : [])])

let asking = false
const look = (q: string[]) => get<Found>('/cards?' + [...q, 'today=' + today.peek(), ...(home.peek() ? ['first=' + home.peek()] : [])].join('&'))
/** One request at a time. What was typed or picked meanwhile is asked for after it. */
async function ask(again = false) {
  if (asking) return
  asking = true
  for (;;) {
    const { words } = typed.peek(), by = sel.peek(), to = JSON.stringify([words, by, old.peek(), home.peek()]), some = words || by.some((p) => p !== every)
    if (!some) answer.value = null
    const done = some ? to === answer.peek()?.to : counted.peek()?.words === ''
    if (done && !again) break
    const q = words ? ['text=' + encodeURIComponent(words)] : [], counts = again || counted.peek()?.words !== words
    waits.value = !!some
    const narrowed = [...q, ...by.map((p) => split(p).map(encodeURIComponent).join('='))]
    await until(async () => {
      if (again || !all.peek()) { all.value = await look(['counts=true']); again = false }
      const part = { to, words, picked: by.length > 0, found: { cards: [], more: false }, old: [] }, kinds = (of: Found | null) => { if (counts) counted.value = { words, counts: of?.counts ?? [] } }
      try {
        // The counts are for any pick, so the picks aren't said there.
        const [found, sums] = await Promise.all([some ? look(narrowed) : undefined, counts && words ? look([...q, 'counts=true']) : all.peek()])
        const gone = found?.archived && old.peek() ? (await look([...narrowed, 'archived=true'])).cards : []
        batch(() => { kinds(sums); if (found) answer.value = { ...part, found, old: gone } })
      } catch (e) {
        if (!(e instanceof ApiError) || e.status >= 500) throw e
        batch(() => { kinds(null); answer.value = { ...part, problem: e.message } })
      }
    })
    again = false
  }
  asking = waits.value = false
}

/* What can be done */

const point = (c: FoundCard) => { at.value = c.id; expectCard(c.id) }
const write = (q: string, p = picks.peek()) => { batch(() => { text.value = q; picks.value = p; at.value = ''; row.value = 0 }); ask() }
/** A whole value becomes a pick once something follows it. */
function type(q: string) {
  const r = read(q, values.peek())
  write(r.picks.length ? r.left : q, r.picks.length ? sorted([...picks.peek(), ...r.picks]) : undefined)
}
/** Takes the place of what was typed for it. */
function flip(p: Pick) {
  const has = picks.peek().includes(p), { live, words } = typed.peek(), now = has ? picks.peek().filter((x) => x !== p) : sorted([...picks.peek(), p])
  write(has ? text.peek() : live && words ? words + ' ' : '', now.filter((x) => x !== every || now.filter((y) => kind(y) === 'label').length > 1))
}

const Marked = ({ text, words }: { text: string; words: string }) => <>{words ? parts(text, words).map((x, i) => i % 2 ? <mark key={i}>{x}</mark> : x) : text}</>

function Hit({ c, on, words, gone }: { c: FoundCard; on: boolean; words: string; gone?: boolean }) {
  const f = c.found
  return (
    <a class={'hit' + (gone ? ' gone' : '')} href={'/b/' + c.code} role="option" id={'hit' + c.id} tabIndex={-1} aria-selected={on} onPointerMove={on ? undefined : () => point(c)}>
      <span class="title"><Marked text={c.title} words={words} /></span>
      {gone ? <span class="in"><span class="dot" data-c={shownBoards.value?.find((b) => b.id === c.boardId)?.color} />{c.boardName}</span> : <span class="at" data-lc={c.listColor}>{c.listName}</span>}
      {f && <span class="where">{f.author ? <By a={f.author} /> : f.in === 'item' ? <Check /> : <Text />}<span class="cut">{f.author && <>{nameOf(f.author)}: </>}<Marked text={f.text} words={words} /></span></span>}
    </a>
  )
}

const no: Record<Op, string> = { label: 'No label', assignee: 'Nobody', due: 'No date', board: 'No board' }, titles = { label: 'Labels', assignee: 'Assigned to', due: 'Due', board: 'Boards' }
const say = (p: Pick, n: number) => [called(p, known.value), means(p, known.value), plural(n, 'card')].filter(Boolean).join(', ')

/** All that a board can be filtered by, on a phone. What is picked shows on the board once somebody asks for that. */
function Panel({ on, by, view, save }: { on: string | undefined; by: Pick[]; view: (to: string) => void; save: () => void }) {
  const b = boards.value.find((b) => b.id === on), k = { ...known.value, ...(b && { soon: b.dueSoon }) }, board = shownBoard(on ?? '').value, labels = by.filter((p) => kind(p) === 'label').length
  const texts = b?.views.map((v) => v.text).join('\n')
  useEffect(() => { for (const v of b?.views ?? []) if (v.text && !v.cardsPerList) need(on!, v.text) }, [on, texts])
  const open = on === here.value.board && same(by, filter.value) ? openView.value?.id : undefined
  const some = (name: string, all: Pick[], ways?: ComponentChildren) => all.length > 0 && <section><div class="fh"><h3 class="lab">{name}</h3>{ways}</div><div class="pcs">{all.map((p) => {
    const has = picks.value.includes(p), n = left(p, kind(p) === 'board' ? undefined : on)
    return <button key={p} type="button" class={'pchip' + (n || has ? '' : ' zero')} aria-pressed={has} aria-label={say(p, n)} onClick={() => flip(p)}><Chip p={p} known={k} />{has ? <Tick /> : <span class="n">{n}</span>}</button>
  })}</div></section>
  const mine = (kind: string) => picks.value.filter((p) => p.startsWith(kind + '=')), people = on && all.value?.counts?.filter((c) => c.boardId === on).map((c) => c.assignee)
  return <div class="panel">
    {b && <section><div class="fh"><h3 class="lab">Views</h3></div><div class="pcs">
      {b.views.map((v) => <button key={v.id} type="button" class="pchip" aria-current={v.id === open} onClick={() => view(viewPath(on!, v))}><span class="lb pl"><Mark /><span class="v">{v.name}</span></span><span class="n">{v.cardsPerList ? v.cardsPerList.reduce((n, x) => n + x, 0) : v.text ? board ? count(board, picksOf(v)) : 0 : sum([...picksOf(v), 'board=' + on])}</span></button>)}
      {b.role !== 'read' && <button type="button" class="pchip new" disabled={!by.length || b.views.some((v) => same(picksOf(v), by))} onClick={save}><New />Create new view</button>}
    </div></section>}
    {some('Labels', [...new Set([...labelsOn(on).map((l) => 'label=' + l), ...mine('label')])], labels > 1 && <Seg label="Cards with any or all of these labels" options={[{ id: 'any', label: 'Any' }, { id: 'all', label: 'All' }]} value={by.includes(every) ? 'all' : 'any'} pick={(x) => write(text.peek(), x === 'all' ? [...picks.peek(), every] : picks.peek().filter((p) => p !== every))} />)}
    {some('Assigned to', [...new Set(['person=me', ...[...k.who.keys()].filter((id) => !b || b.people.some((p) => p.id === id) || people && people.includes(id)).map((id) => 'person=' + id), 'person=nobody', ...mine('person')])])}
    {some('Due', ['due=late', 'due=soon'])}
    {some('Board', boards.value.map((b) => 'board=' + b.id))}
  </div>
}

/** `from` is the page it was opened on. On another one a card from it is open, and it waits out of sight. */
export function Search({ from, board, close }: { from: string; board: string | undefined; close: () => void }) {
  const el = useRef<HTMLDialogElement>(null), box = useRef<HTMLDivElement>(null), list = useRef<HTMLDivElement>(null), field = useRef<HTMLInputElement>(null)
  const a = answer.value, shown = path.value === from, was = useRef({ top: 0, high: 0, back: false, grows: undefined as Animation | undefined }), before = useRef(document.activeElement), pressed = useRef(false), moved = useRef(false)
  const small = phone.matches
  useEffect(watchBoards, [])
  useEffect(() => () => (before.current as HTMLElement | null)?.focus?.({ preventScroll: true }), [])
  // With J and K it can have become another card than the one that was opened.
  const card = here.value.card
  if (!shown && card) at.value = card
  useLayoutEffect(() => {
    if (!shown) return
    const d = el.current!, w = was.current
    d.classList.toggle('back', w.back)
    d.showModal()
    // On a phone the keyboard would cover the filter, so it only comes with a tap on the field.
    if (!small) field.current!.focus()
    if (w.back) { list.current?.scrollTo(0, w.top); see() }
    else {
      if (!small) field.current!.select()
      batch(() => {
        home.value = board
        if (!small) return
        const now = filter.peek(), words = now.find((p) => kind(p) === 'text')
        picks.value = sorted(now.filter((p) => kind(p) !== 'text')); text.value = words ? split(words)[1] : ''
      })
    }
    if (small && !w.back) opened(d)
    ask(true)
    return () => { w.back = true; d.close() }
  }, [shown])

  const { live, odd, words } = typed.value, q = text.value, idle = !q.trim(), by = picks.value, k = known.value
  // After an operator: what can follow it. What starts like that comes first.
  const t = low(live?.text ?? ''), starts = (v: Value) => v.names.some((n) => low(n).startsWith(t))
  const rows = live ? values.value[live.op].filter((v) => !by.includes(v.p) && v.names.some((n) => low(n).includes(t))).sort((x, y) => +starts(y) - +starts(x)).slice(0, 40) : [], on = Math.min(row.value, rows.length - 1)
  // After plain words: the filters that are called the same.
  const alike = !live && words.length > 1 ? Object.values(values.value).flat().filter((v) => !by.includes(v.p) && v.names.some((n) => (' ' + low(n)).replaceAll(':', ' ').includes(' ' + low(words)))).slice(0, 5) : []
  const next = live ? undefined : begins(q), whole = live?.text && rows[on]?.names.map((n) => live.short ? n.replace(/^@/, '') : n).find((n) => low(n).startsWith(t))
  const rest = next ? next.slice(/[a-z]+$/i.exec(q)![0].length) + ':' : whole ? whole.slice(live!.text.length) : ''

  const found = new Map<string, FoundCard[]>()
  for (const c of a?.found.cards ?? []) found.set(c.boardId, [...found.get(c.boardId) ?? [], c])
  const cards = [...found.values()].flat(), both = [...cards, ...a?.old ?? []], n = a?.found.archived

  // Where it can show: on the board that was named, or on the one that is open.
  const named = sel.value.filter((p) => kind(p) === 'board').map((p) => split(p)[1]), to = named.length ? named.length > 1 ? undefined : named[0] : home.value, target = k.boards!.find((b) => b.id === to)
  const spelled = new Map(target ? labelsOn(to).map((l) => [low(l), l]) : [])
  const f = [...sel.value.filter((p) => !/^(board|labels)=/.test(p)).map((p) => p.startsWith('label=') ? 'label=' + (spelled.get(low(split(p)[1])) ?? split(p)[1]) : p), ...(words ? ['text=' + words] : []), ...(sel.value.includes(every) ? [every] : [])]
  const fit = target ? sum([...sel.value.filter((p) => kind(p) !== 'board'), 'board=' + to]) : 0, able = !f.length || fit > 0 || counted.value?.words !== words
  const can = !!target && !(to === here.value.board && !here.value.card && same(f, filter.value)) && (f.length > 0 || to !== home.value || small && filter.value.length > 0)
  const plain = to === home.value ? 'Show the whole board' : 'Open ' + target?.name
  const show = async (then?: () => void) => {
    // So that all of them show at once. The server can be away.
    if (words) await Promise.race([need(to!, words), new Promise((ok) => setTimeout(ok, 600))])
    close()
    if (to !== here.peek().board) go(boardPath(to!), false, undefined, f.length ? f : undefined)
    else { if (here.peek().card) go(boardPath(to!)); setFilter(f, !small || !f.length) }
    then?.()
  }
  const now = at.value === 'show' && can && able ? 'show' : both.find((c) => c.id === at.value) ?? both[0] ?? (can && able ? 'show' : undefined)

  // What was found is another height.
  useLayoutEffect(() => {
    const w = was.current, b = box.current!
    w.grows?.cancel()
    const high = b.offsetHeight, last = w.high
    w.high = high
    if (!small && last && high && last !== high && !matchMedia('(prefers-reduced-motion: reduce)').matches) w.grows = b.animate({ height: [last + 'px', high + 'px'] }, { duration: 180, easing: 'cubic-bezier(.2, .8, .2, 1)' })
  }, [a, rows.length, alike.length, by.length, odd.length, can, idle])
  const see = () => list.current?.querySelector('[aria-selected=true]')?.scrollIntoView({ block: 'nearest' })
  useLayoutEffect(() => { if (moved.current) see(); moved.current = false }, [at.value, row.value])
  const back = () => { if (!small) field.current!.focus({ preventScroll: true }) }
  const open = (e: MouseEvent) => {
    const a = (e.target as Element).closest('a')
    if (!a || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return
    e.preventDefault()
    a.pathname === from ? close() : go(a.pathname, false, { ids: both.map((c) => c.id), list: 'the results', old: true })
  }
  const op = (o: Op) => { write(withOp(q, o, live)); const i = field.current!; i.value = text.peek(); i.focus({ preventScroll: true }); i.setSelectionRange(999, 999) }
  const key = (e: KeyboardEvent) => {
    const step = { ArrowDown: 1, ArrowUp: -1 }[e.key], i = e.currentTarget as HTMLInputElement
    if (e.isComposing) return
    if (!e.shiftKey && (e.key === 'Tab' || e.key === 'ArrowRight' && i.selectionStart === q.length) && (next || rows.length && (rest || e.key === 'Tab'))) { e.preventDefault(); next ? op(next) : flip(rows[on]!.p) }
    else if (step && rows.length) { e.preventDefault(); moved.current = true; row.value = (on + step + rows.length) % rows.length }
    else if (step && now) { e.preventDefault(); moved.current = true; const line = [...(can && able && !small ? ['show' as const] : []), ...both], to = line[(line.indexOf(now) + step + line.length) % line.length]; if (to === 'show') at.value = to; else if (to) point(to) }
    else if (e.key === 'Enter') {
      e.preventDefault()
      if (e.shiftKey) { if (can && able) show() }
      else if (rows.length) flip(rows[on]!.p)
      else if (small) i.blur()
      else list.current?.querySelector('[aria-selected=true]')?.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, metaKey: e.metaKey, ctrlKey: e.ctrlKey }))
    } else if (e.key === 'Backspace' && !q && by.length) { e.preventDefault(); flip(by.findLast((p) => p !== every)!) }
  }
  const results = a && <>
      {[...found].map(([id, cards]) => { const b = shownBoards.value?.find((b) => b.id === id); return (
        <section key={id} role="group" aria-label={cards[0]!.boardName}><h2><span class="dot" data-c={b?.color} />{cards[0]!.boardName}{id === home.value && <small>This board</small>}</h2>{cards.map((c) => <Hit key={c.id} c={c} on={!rows.length && c === now} words={a.words} />)}</section>
      ) })}
      {a.found.more && <p class="hint">There are more. Use more words to find them.</p>}
      {!cards.length && (!live || a.words) && <p class="nil" role="status">{a.problem ?? (a.words ? <>No card has <b>“{a.words}”</b>{a.picked && ' and fits the filter'}.</> : 'No card fits all of this.')}</p>}
      {n && <button class="item past" aria-expanded={old.value} onClick={() => { old.value = !old.value; back(); ask() }}><Box />{old.value ? 'Hide archived cards' : `${n}${cards.length ? ' more' : ''} in the archive`}</button>}
      {a.old.map((c) => <Hit key={c.id} c={c} on={!rows.length && c === now} words={a.words} gone />)}
  </>
  const lit = live ? live.short ? '@me' : live.op : next, panel = small && idle
  return (
    <dialog ref={el} class={'over find' + (shown ? '' : ' off')} aria-label={small ? 'Search and filter' : 'Search'} onCancel={(e) => { e.preventDefault(); close() }} onPointerDown={(e) => { pressed.current = e.target === e.currentTarget }} onClick={(e) => { if (e.target === e.currentTarget && pressed.current) close(); else open(e) }}
      // The field stays in use, and so does the keyboard of a phone.
      onMouseDown={(e) => { if ((e.target as Element).closest('button')) e.preventDefault() }}>
      <div class="dlg" ref={box} tabIndex={-1} autofocus={small}>
        <div class="ask">
          {waits.value ? <span class="mark" data-s="saving" /> : null}<Look />
          <div class="toks">
            {groups(by, by.includes(every)).map((g) => <div key={g[0]} class="fgrp">{g.map((p, i) => <button key={p} type="button" class="fchip" data-tip={tip(p, k)} aria-label={`${i ? 'or ' : ''}${called(p, k)}, take it out`} onClick={() => { flip(p); back() }}><Chip p={p} known={k} off /></button>)}</div>)}
            <div class="inp">
              {rest && q.length < 40 && <span class="gho" aria-hidden="true"><i>{q}</i>{rest}{!small && <kbd>Tab</kbd>}</span>}
              <input ref={field} type="text" enterkeyhint={small ? 'search' : 'go'} autocomplete="off" autocapitalize="off" spellcheck={false} maxLength={200} role="combobox" aria-autocomplete="list" aria-expanded={!!now || rows.length > 0} aria-controls={rows.length ? 'vals' : 'hits'} aria-activedescendant={rows.length ? 'val' + on : now === 'show' ? 'hitshow' : now && 'hit' + now.id} aria-label="Search all boards" placeholder={by.length ? 'Add words' : small && home.value ? 'Search, or pick a filter above' : 'Search all boards'} data-kept value={q}
                onInput={(e) => { type(e.currentTarget.value); if (e.currentTarget.value !== text.peek()) e.currentTarget.value = text.peek(); list.current?.scrollTo(0, 0) }} onKeyDown={key} />
            </div>
          </div>
          <button class="ico" onClick={close}><Close label="Close" /></button>
        </div>
        {small && (can && able || by.length > 0) && <div class="showbar">{can && <button type="button" class="btn" disabled={!able} onClick={() => show()}><span class="cut">{!f.length ? plain : fit || able ? `Show ${plural(fit, 'card')} on ${target!.name}` : 'No cards match'}</span></button>}<button type="button" class="btn sec" onClick={() => write('', [])}>Clear</button></div>}
        {!(small && idle) && <div class={'tips' + (!small && idle && !by.length ? ' alone' : '')} role="group" aria-label="Narrow it down"><span class="tipl">Narrow it down</span>{(Object.keys(ops) as Op[]).map((o) => <button key={o} type="button" aria-label={'Narrow by ' + o} data-on={lit === o} onClick={() => op(o)}>{o}:</button>)}<button type="button" aria-label="Assigned to me" data-on={lit === '@me'} onClick={() => { write(live ? words && words + ' ' : q, sorted([...by, 'person=me'])); back() }}>@me</button></div>}
        {(small || !idle || by.length > 0) && <div class="found" ref={list} onTouchMove={() => { if (small) field.current!.blur() }} onScroll={(e) => { if (shown) was.current.top = e.currentTarget.scrollTop }}>
          {panel && <Panel on={to} by={f} view={(v) => { close(); go(v) }} save={() => show(() => { naming.value = true })} />}
          {rows.length > 0 && <div class="sugs" role="listbox" id="vals" aria-label={titles[live!.op]}><p class="lab">{titles[live!.op]}</p>{rows.map(({ p }, i) => { const n = left(p), says = means(p, k); return <button key={p} id={'val' + i} type="button" tabIndex={-1} class={'item' + (i === on ? ' cur' : '')} role="option" aria-selected={i === on} aria-label={say(p, n)} onClick={() => { flip(p); back() }}><Chip p={p} known={k} />{says && <span class="whom">{says}</span>}<span class="hint">{n}</span></button> })}</div>}
          {live && !rows.length && all.value && t && !live.picks.length && <p class="nil" role="status">{no[live.op]} is called “{live.text}”.</p>}
          {odd[0] && all.value && <p class="nil" role="status">{no[odd[0][0]]} is called “{odd[0][1]}”.</p>}
          {alike.length > 0 && <div class="byf"><span class="lab">Filter by</span>{alike.map(({ p }) => <button key={p} type="button" class="pchip" aria-label={'Filter by ' + called(p, k)} onClick={() => { flip(p); back() }}><Chip p={p} known={k} /></button>)}</div>}
          <div id="hits" role="listbox" aria-label="Cards">
            {can && !small && !rows.length && (able || cards.length > 0) && <button type="button" id="hitshow" class="item showon" tabIndex={-1} role="option" aria-selected={now === 'show'} disabled={!able} onClick={() => show()} onPointerMove={() => { at.value = 'show' }}><New /><span class="cut">{!f.length ? plain : able ? `Show ${fit === 1 ? 'this card' : `these ${fit} cards`} on ${target!.name}` : `No cards match on ${target!.name}`}</span><kbd>Shift</kbd><kbd>Enter</kbd></button>}
            {results}
          </div>
        </div>}
      </div>
    </dialog>
  )
}
