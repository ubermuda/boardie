import { get } from './api'
import { logos, pictures } from './faces'
import type { ComponentChildren, FunctionComponent, Ref } from 'preact'
import { h } from 'preact'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { signal } from '@preact/signals'
import { Bot, Calendar, ChevronDown, ChevronsRightLeft, Ellipsis, MessageSquare, Paperclip, Plus as PlusShape, Settings, SquareCheck, TextAlignStart, type IconNode, UserPlus, X } from 'lucide'
import { usePages } from './cardmenu'
import { daysTo, dueText } from './due'
import { split } from './labels'
import { canEdit, mine, session, settled, states, until, working } from './store'
import { news } from './recap'
import type { ActorRef, Card, PersonRef } from './types'
import { keep, kept } from './drafts'

export type Svg = { size?: number; label?: string }
/** An icon from Lucide, with lines of the same thickness at every size. */
export const icon = (shape: IconNode, usual = 16, line = 1.7) => ({ size = usual, label }: Svg) => (
  <svg width={size} height={size} viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width={line * 24 / size} stroke-linecap="round" stroke-linejoin="round" {...(label ? { role: 'img', 'aria-label': label } : { 'aria-hidden': true })}>{shape.map(([tag, at]) => h(tag, at))}</svg>
)
export const Close = icon(X, 20, 2)
const Shut = icon(X, 16, 2.1)
export const Plus = icon(PlusShape, 16, 2.1)
export const Down = icon(ChevronDown, 16, 2)
/** Opens the settings of one thing, such as a board. */
export const Cog = icon(Settings)
export const Fold = icon(ChevronsRightLeft, 20, 1.7)
export const Dots = icon(Ellipsis, 20, 2.6)
/** The bird. Its blue is lighter in the dark, whichever way that was chosen. Whole numbers are close enough at this size. */
export const bird = { box: '108 125 1010 1010', body: 'M492 498C490 336 605 189 762 189C860 189 933 238 984 322C1000 328 1081 361 1088 364C1097 369 1104 376 1104 387C1104 397 1099 402 1093 407C1086 414 1045 438 1032 448C1007 466 992 489 992 520C992 560 993 600 993 640C993 727 982 806 935 880C864 994 715 1071 583 1071C467 1071 355 1008 297 881C344 904 381 917 435 917C556 917 722 828 722 691C722 626 679 574 622 548C582 529 534 516 492 498Z', wing: 'M247 426C273 426 294 433 318 444C375 473 418 499 480 526C521 543 576 559 609 575C655 596 692 638 692 690C692 804 548 887 435 887C257 887 122 690 122 557C122 484 177 426 247 426Z' }
/** `flaps` is once, when it appears. */
export const Logo = ({ size = 26, flaps = false }: { size?: number; flaps?: boolean }) => <svg class={'logo' + (flaps ? ' flaps' : '')} width={size} height={size} viewBox={bird.box} aria-hidden="true"><path fill-rule="evenodd" d={bird.body + 'M783.9 374.6a50.2 50.2 0 1 0 100.4 0a50.2 50.2 0 1 0 -100.4 0Z'} /><path d={bird.wing} /></svg>
export const Text = icon(TextAlignStart)
export const Check = icon(SquareCheck)
export const Speech = icon(MessageSquare)
export const Clip = icon(Paperclip)
export const Join = icon(UserPlus)
export const Day = icon(Calendar)

export const size = (n: number) => n > 1048576 ? (n / 1048576).toFixed(1) + ' MB' : Math.max(1, Math.round(n / 1024)) + ' KB'

/** Focuses something when it appears. */
export const focus = (el: HTMLElement | null) => { if (el && !el.dataset.met) { el.dataset.met = 'y'; el.focus({ preventScroll: true }); el.scrollIntoView?.({ block: 'nearest' }) } }

/** Says what happens on the board to screen readers, which can't see it. */
export const Said = () => <p class="said" role="status">{news.value.length > 3 ? plural(news.value.length, 'change') + ' on this board'
  : news.value.map(({ line: l, at = '' }) => `${nameOf(l.actor)} ${l.did}${at}${l.title ? ': ' + l.title : ''}.`).join(' ')}</p>

/** The browser's own dialog: it keeps the focus inside and gives it back. */
export function Dialog({ label, width, close, children, center, padded = true, tall, alert, drop, dropText }: { label: string; width: number; close: () => void; children: ComponentChildren; center?: boolean; padded?: boolean; /** Its `.body` scrolls, and the rest stays. */ tall?: boolean; alert?: boolean; drop?: (files: File[]) => void; dropText?: string }) {
  const ref = useRef<HTMLDialogElement>(null)
  const from = useRef(document.activeElement)
  useLayoutEffect(() => { const d = ref.current!, start = d.querySelector<HTMLElement>('[data-met]'); d.showModal(); (start ?? d).focus({ preventScroll: true }); return () => { d.close(); (from.current as HTMLElement | null)?.focus?.({ preventScroll: true }) } }, [])
  const pressed = useRef(false)
  const [over, setOver] = useState(false), leaving = useRef(0)
  // A file dropped anywhere is caught, so the browser never leaves the page to open it.
  const dragged = (e: DragEvent) => {
    if (!drop || !e.dataTransfer?.types.includes('Files')) return
    e.preventDefault()
    e.dataTransfer.dropEffect = dropText ? 'copy' : 'none'
    clearTimeout(leaving.current)
    setOver(!!dropText)
  }
  return (
    <dialog ref={ref} tabIndex={-1} class={'over' + (center ? ' center' : '')} aria-label={label} role={alert ? 'alertdialog' : undefined}
      onCancel={(e) => { e.preventDefault(); if (e.target === e.currentTarget) close() }}
      onDragEnter={dragged} onDragOver={dragged} onDragLeave={() => { clearTimeout(leaving.current); leaving.current = window.setTimeout(() => setOver(false), 100) }}
      onDrop={(e) => {
        dragged(e); setOver(false)
        if (!drop || !dropText || !e.dataTransfer?.types.includes('Files')) return
        // Folders arrive as files that can't be read.
        drop([...e.dataTransfer.items].filter((i) => i.kind === 'file' && !i.webkitGetAsEntry()?.isDirectory).map((i) => i.getAsFile()).filter((f) => f !== null))
      }}
      onPointerDown={(e) => { pressed.current = e.target === e.currentTarget }}
      onClick={(e) => { if (e.target === e.currentTarget && pressed.current) close() }}>
      <div class={'dlg' + (padded ? ' pad' : '') + (tall ? ' tall' : '')} style={`max-width:${width}px`}>{children}{over && <div class="drop"><span>{dropText}</span></div>}</div>
      {/* The one of the page can't be heard while this is open. */}
      <Said />
    </dialog>
  )
}

/** A small panel that closes on Escape and on a click elsewhere. */
export function Pop({ close, children, class: c = '', style, page }: { close: () => void; children: ComponentChildren; class?: string; style?: string; /** Which of its pages shows. Later ones are further to the right. */ page?: boolean | number }) {
  const ref = useRef<HTMLDivElement>(null)
  useLayoutEffect(usePages(ref, page), [page])
  useEffect(() => {
    const away = (e: Event) => { const box = ref.current?.parentElement; if (box && !box.contains(e.target as Node)) close() }
    const key = (e: KeyboardEvent) => { if (e.key === 'Escape' && !(e.target as Element).closest('[data-esc]')) { e.stopPropagation(); close(); ref.current?.parentElement?.querySelector<HTMLElement>('[aria-expanded]')?.focus() } }
    document.addEventListener('pointerdown', away, true)
    document.addEventListener('keydown', key, true)
    return () => { document.removeEventListener('pointerdown', away, true); document.removeEventListener('keydown', key, true) }
  }, [])
  return <div ref={ref} class={'pop ' + c} style={style}>{children}</div>
}

/** A button that opens a form under it, and closes it again. Its width stays the same, so it stays under the pointer. */
export function Opener({ open, icon: Icon = Plus, button, class: c = '', children, ...rest }: { open: boolean; icon?: typeof Plus | undefined; button: Ref<HTMLButtonElement>; class?: string; children: ComponentChildren } & Record<string, unknown>) {
  const ref = useRef<HTMLSpanElement>(null), was = useRef(open)
  // A plus is a cross that is turned, so both icons turn on the same spot and look like one.
  // They turn a little further than they need to.
  useLayoutEffect(() => {
    if (was.current === open) return
    was.current = open
    if (matchMedia('(prefers-reduced-motion: reduce)').matches) return
    const both = [ref.current!, ref.current!.nextElementSibling!]
    // Pressed again on the way, they turn back from where they are.
    const on = both.flatMap((x) => x.getAnimations({ subtree: true }))
    if (on.length) return on.forEach((a) => a.reverse())
    const left = both.map((x) => x.firstElementChild!.getBoundingClientRect().left)
    both.forEach((x, i) => {
      const time = { duration: 220, easing: 'ease-in-out', direction: i === +open ? 'normal' : 'reverse' } as const
      x.animate({ visibility: ['visible', 'visible'], translate: [left[1 - i]! - left[i]! + 'px', '0px'] }, time)
      x.firstElementChild!.animate({ rotate: [i ? '-135deg' : '135deg', '0deg'], opacity: [0, 1] }, time)
      // One label is gone before the other comes, so that they are never on top of each other.
      x.lastElementChild!.animate({ opacity: [0, 0, 1] }, time)
    })
  }, [open])
  return <button class={'btn opens ' + c} ref={button} data-open={open} aria-expanded={open} {...rest}><span ref={ref}><Icon /><span>{children}</span></span><span><Shut /><span>Close</span></span></button>
}

/** Text that the browser keeps while it isn't saved. */
export function useDraft(id: string) {
  const [text, show] = useState(() => kept(id))
  return [text, (t: string) => { show(t); keep(id, t) }] as const
}

// What the server refused, by the ID of the thing, until it is saved or put back.
const refused = new Map<string, string>()
/** A text box that saves when it is left or on Enter, and Escape puts it back. What couldn't be saved stays
 *  in it, and is only tried again on Enter or after a change. `again` opens the box when it is gone by then. */
export function Edit({ value, save, done, held, again, multiline, take: outer, ...rest }: { take?: (el: HTMLElement | null) => void; value: string; save: (v: string) => Promise<unknown>; done?: () => void; held: string; again?: () => void; multiline?: boolean } & Record<string, unknown>) {
  const [draft, set] = useState<string | null>(() => refused.get(held) ?? null), bad = draft !== null && draft === refused.get(held)
  const el = useRef<HTMLInputElement & HTMLTextAreaElement>(null)
  const drop = useRef(false), enter = useRef(false)
  const fit = () => {
    const t = el.current
    if (!multiline || !t) return
    // Measured without a scrollbar, which would take width from the text. The height includes the border.
    Object.assign(t.style, { height: 'auto', overflowY: 'hidden' })
    t.style.height = t.scrollHeight + t.offsetHeight - t.clientHeight + 'px'
    t.style.overflowY = ''
  }
  useLayoutEffect(fit, [draft, value])
  useEffect(() => { if (!multiline) return; addEventListener('resize', fit); return () => removeEventListener('resize', fit) }, [])
  const Tag = (multiline ? 'textarea' : 'input') as unknown as FunctionComponent<Record<string, unknown>>
  return (
    <Tag class="field" {...rest} aria-invalid={bad} ref={(e: HTMLInputElement & HTMLTextAreaElement | null) => { el.current = e!; if (typeof outer === 'function') outer(e) }} value={draft ?? value} rows={multiline ? 1 : undefined}
      onInput={(e: Event) => set((e.target as HTMLInputElement).value.replace(/\n/g, ''))}
      onKeyDown={(e: KeyboardEvent) => {
        if (e.key === 'Enter' && !e.isComposing) { e.preventDefault(); enter.current = true; el.current!.blur() }
        if (e.key === 'Escape' && (draft !== null || done)) { e.preventDefault(); e.stopPropagation(); drop.current = true; el.current!.blur() }
      }}
      onBlur={() => {
        const v = draft?.trim(), on = v && v !== value && !drop.current, same = bad && !enter.current
        drop.current = enter.current = false
        if (on && (same || !canEdit())) return
        refused.delete(held)
        set(null); done?.()
        if (on) save(v).then((ok) => {
          if (ok) return
          refused.set(held, v); set(v)
          if (!document.activeElement?.matches('input, textarea')) again?.()
        })
      }} />
  )
}

const day = 86_400_000
export function when(at: string): string {
  const d = new Date(at), ago = Date.now() - d.getTime()
  if (ago < 60_000) return 'Just now'
  if (ago < 3_600_000) return `${Math.floor(ago / 60_000)} min ago`
  const today = new Date(); today.setHours(0, 0, 0, 0)
  const time = d.toLocaleTimeString(undefined, { hour: 'numeric', minute: '2-digit' })
  if (d >= today) return `Today, ${time}`
  if (d.getTime() >= today.getTime() - day) return `Yesterday, ${time}`
  return `${d.toLocaleDateString(undefined, { day: 'numeric', month: 'short', ...(d.getFullYear() !== today.getFullYear() && { year: 'numeric' }) })}, ${time}`
}
export const Time = ({ at }: { at: string }) => <time class="hint" dateTime={at} data-tip={new Date(at).toLocaleString()}>{when(at)}</time>

/** In two parts when it has a value. With `bare` the pill around it is there already. */
export const Label = ({ l, color, bare }: { l: string; color?: string; bare?: boolean }) => { const [name, value] = split(l), text = <>{value && <span class="k">{name}</span>}<span class="v">{value || name}</span></>; return bare ? text : <span class="lb" data-h={color}>{text}</span> }
/** The line of labels on the front of a card. `colors` has one for each, with spaces in between. */
export const Tags = ({ all, colors, up }: { all: string[]; colors: string; up: boolean }) => <span class={up ? 'tags up' : 'tags'}>{all.map((l, i) => <Label key={l} l={l} color={colors.split(' ')[i]!} />)}</span>

/** When a card is due. */
export const Due = ({ day, done }: { day: string; done?: boolean | undefined }) => { const n = done ? 1 : daysTo(day); return <span class={'due' + (n < 0 ? ' late' : n ? '' : ' today')}><Day label="Due" />{dueText(day, done)}</span> }
/** The face of whoever has a card, with a ring while an agent works on it. `named` is for where the name is next to it. */
export function Holder({ id, a, named }: { id: string; a: ActorRef; named?: boolean }) {
  const on = working(id, a), name = `${a.name} ${whose(a)}`.trim(), tip = on ? name + ' is working on this' : named ? undefined : name
  return <span class={on ? 'to works' : 'to'} role={tip ? 'img' : undefined} aria-label={on ? tip : tip && 'Assigned to ' + nameOf(a)} data-tip={tip}><By a={a} /></span>
}
/** What the front of a card shows, in the order that its board says. What is hidden has a minus there. */
export function Signs({ c, front, due }: { c: Pick<Card, 'id' | 'hasDescription' | 'itemsDone' | 'itemsTotal' | 'comments' | 'attachments' | 'assignee' | 'due'>; front: string; due: boolean }) {
  const all: Record<string, ComponentChildren> = {
    description: c.hasDescription && <span><Text label="Has a description" /></span>,
    checklist: c.itemsTotal > 0 && <span><Check label="Checklist" />{c.itemsDone}/{c.itemsTotal}</span>,
    comments: c.comments > 0 && <span><Speech label="Comments" />{c.comments}</span>,
    attachments: c.attachments > 0 && <span><Clip label="Attachments" />{c.attachments}</span>,
    due: due && <Due day={c.due!} />,
  }
  const shown = front.split(' ').map((x) => all[x]).filter(Boolean)
  return shown.length || c.assignee ? <span class="meta">{shown}{c.assignee && <Holder id={c.id} a={c.assignee} />}</span> : null
}

const Robot = icon(Bot, 16, 1.8)
/** An agent's face: its logo or picture, or its first letter when it has none. */
export const Face = ({ name, color, icon }: { name: string; color: string | undefined; icon: string | undefined }) => {
  const logo = logos[icon ?? ''], file = (logo ?? pictures[icon ?? ''])?.file
  return <span class={logo ? 'face auto logoed' : 'face auto'} data-f={color} aria-hidden="true">{logo?.colors ? <img src={logo.file} alt="" /> : file ? <i style={`--file:url("${file}")`} /> : name.slice(0, 1).toUpperCase()}</span>
}
/** A person's round face: their picture, or the first letter of their name on their own color. */
export const Mug = ({ p, class: c = '' }: { p: { name: string; id?: string | undefined; color?: string | undefined; picture?: string | undefined }; class?: string }) => <span class={'face who ' + c} data-f={p.color} aria-hidden="true">{p.picture ? <img src={`/api/v1/people/${p.id}/picture/${p.picture}`} alt="" /> : [...p.name][0]?.toUpperCase()}</span>
/** The face of whoever did something. */
export const By = ({ a }: { a: ActorRef }) => a.automated ? <Face name={a.name} color={a.color} icon={a.icon} /> : <Mug p={{ ...a, id: a.personId! }} />
/** The faces of a few people, on top of each other, each with a tooltip. */
export const Heads = ({ people, most = 4 }: { people: PersonRef[]; most?: number }) => {
  const shown = people.length > most ? people.slice(0, most - 1) : people
  return <span class="heads" aria-hidden="true">{shown.map((p) => <span key={p.id} data-tip={p.name}><Mug p={p} /></span>)}{people.length > shown.length && <span data-tip={list(people.slice(shown.length).map((p) => p.name))}><span class="face others">+{people.length - shown.length}</span></span>}</span>
}
/** Everyone on a board, except whoever is looking at it. */
export const others = (all: PersonRef[] | undefined) => (all ?? []).filter((p) => p.id !== session.value.person?.id)
export const list = (names: string[]) => new Intl.ListFormat('en').format(names)
/** Three dots that breathe: somebody is busy. */
export const Busy = () => <span class="busy"><i /><i /><i /></span>
/** Marks what an agent or script did. */
export const Auto = () => <span class="bot" data-tip="Automated"><Robot label="Automated" /></span>
/** Two or three short choices. The marker slides to the one that is picked. */
export function Seg<T extends string>({ label, options, value, pick, class: c = '' }: { label: string; options: { id: T; label: string; icon?: FunctionComponent<Svg> }[]; value: T; pick: (id: T) => void; class?: string }) {
  const marker = useRef<HTMLElement>(null), from = useRef<DOMRect | null>(null)
  useLayoutEffect(() => {
    const was = from.current, el = marker.current
    from.current = null
    if (!was || !el || matchMedia('(prefers-reduced-motion: reduce)').matches) return
    const now = el.getBoundingClientRect()
    el.animate({ left: [was.left - now.left + 'px', '0px'], width: [was.width + 'px', now.width + 'px'] }, { duration: 180, easing: 'ease-out' })
  }, [value])
  return (
    <div class={'seg ' + c} role="group" aria-label={label}>
      {options.map((o) => (
        <button key={o.id} type="button" aria-pressed={o.id === value} {...(o.icon && { 'aria-label': o.label, 'data-tip': o.label })} onClick={() => { if (o.id === value) return; from.current = marker.current?.getBoundingClientRect() ?? null; pick(o.id) }}>
          {o.id === value && <i ref={marker} />}<span>{o.icon ? <o.icon /> : o.label}</span>
        </button>
      ))}
    </div>
  )
}
export const who = (a: ActorRef) => mine(a) ? 'You' : a.name
/** Whose agent or script it is, when it is somebody else's. */
export const whose = (a: ActorRef) => a.automated && a.for && a.personId !== session.value.person?.id ? 'for ' + a.for : ''
export const nameOf = (a: ActorRef) => [who(a), whose(a)].filter(Boolean).join(' ')
export const plural = (n: number, one: string) => `${n} ${one}${n === 1 ? '' : 's'}`

/**
 * For a small form: closes it when it is left while still empty, or untouched
 * when that is given. It waits for
 * the mouse button to come up, because closing moves what is below, and the
 * click would land on something else. `shown` is for a form that is not always there.
 */
export function useLeave<T extends HTMLElement>(close: () => void, untouched?: () => boolean, shown = true) {
  const ref = useRef<T>(null), latest = useRef({ close, untouched })
  latest.current = { close, untouched }
  useEffect(() => {
    const el = ref.current
    if (!el) return
    let down = false, timer = 0
    const empty = () => ![...el.querySelectorAll<HTMLInputElement>('input, textarea')].some((i) => i.value.trim())
    const check = () => { if (el.isConnected && !el.contains(document.activeElement) && (latest.current.untouched ?? empty)()) latest.current.close() }
    const press = () => { down = true }
    const release = () => { down = false; clearTimeout(timer); timer = window.setTimeout(check) }
    const out = (e: FocusEvent) => { if (!down && document.hasFocus() && !el.contains(e.relatedTarget as Node | null)) timer = window.setTimeout(check) }
    el.addEventListener('focusout', out)
    addEventListener('pointerdown', press, true)
    addEventListener('pointerup', release, true)
    addEventListener('pointercancel', release, true)
    return () => {
      clearTimeout(timer)
      el.removeEventListener('focusout', out)
      removeEventListener('pointerdown', press, true)
      removeEventListener('pointerup', release, true)
      removeEventListener('pointercancel', release, true)
    }
  }, [shown])
  return ref
}

/** Shows that something is being saved, and that it was. Failing shows a message. */
export function Mark({ state }: { state: 'saving' | 'saved' | undefined }) {
  return state ? <span class="mark" data-s={state} aria-hidden="true" /> : null
}
export const State = ({ id }: { id: string }) => <Mark state={states.value.get(id)} />

/** For when there is nothing to show yet. It only appears when that takes a while. */
export const Wait = () => <div class="wait" role="status" aria-label="Loading"><span class="mark" data-s="saving" /></div>

/** A button that waits for the server, and shows it. `act` returns undefined or false when it failed. */
export function Act({ act, quiet, children, ...rest }: { act: () => Promise<unknown>; quiet?: boolean; children: ComponentChildren } & Record<string, unknown>) {
  const [state, set] = useState<'saving' | 'saved' | undefined>()
  const timer = useRef(0)
  const go = async () => {
    if (state === 'saving') return
    clearTimeout(timer.current)
    set('saving')
    const r = await act()
    const ok = r !== undefined && r !== false && !quiet
    set(ok ? 'saved' : undefined)
    if (ok) timer.current = window.setTimeout(() => set(undefined), 1400)
  }
  return <button type="button" {...rest} data-s={state} aria-busy={state === 'saving'} onClick={go}>{children}</button>
}
/** The same for the button of a form. */
export const saving = (on: boolean) => ({ disabled: on, 'data-s': on ? 'saving' : undefined, 'aria-busy': on })

/** Loads a part of the app the first time it is shown, with `Meanwhile` in its place. When it can't, because there is no
 *  connection or the server has another version by now, the page loads again as soon as the server is there. */
export function later<P extends object>(load: () => Promise<FunctionComponent<P>>, Meanwhile: () => ComponentChildren = () => null) {
  let part: FunctionComponent<P> | null = null, loading: Promise<void> | null = null
  const fetchPart = () => loading ??= load().then((c) => { part = c }, (e) => { loading = null; throw e })
  const Later: FunctionComponent<P> = (props) => {
    const [, again] = useState(0)
    const Part = part
    // Asks what was shown, not what is loaded: the part can arrive between the two, and the page would stay empty.
    useEffect(() => {
      let here = true
      if (!Part) fetchPart().then(() => again(1), () => until(() => get('/session')).then(settled).then(() => { if (here) location.reload() }))
      return () => { here = false }
    }, [])
    return Part ? <Part {...props} /> : <>{Meanwhile()}</>
  }
  return Object.assign(Later, { preload: () => { fetchPart().catch(() => {}) } })
}

export interface Question { title: string; text: string; label: string; safe?: boolean; /** Keeps asking until the server has answered. */ wait?: boolean; yes: () => unknown }
export const question = signal<Question | null>(null)
export function Ask() {
  const q = question.value
  const [busy, setBusy] = useState(false)
  if (!q) return null
  const close = () => { question.value = null }
  const yes = async () => {
    if (!q.wait) { close(); q.yes(); return }
    setBusy(true)
    await q.yes()
    setBusy(false); close()
  }
  return (
    <Dialog label={q.title} width={420} close={close} center alert>
      <h2>{q.title}</h2><p>{q.text}</p>
      <div class="acts"><button class={q.safe ? 'btn' : 'btn danger'} {...saving(busy)} onClick={yes}>{q.label}</button><button class="btn sec" ref={focus} onClick={close}>Cancel</button></div>
    </Dialog>
  )
}
