import type { ComponentChildren, FunctionComponent, JSX } from 'preact'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { signal } from '@preact/signals'
import { states } from './store'

type Svg = { size?: number; label?: string }
export const icon = (box: number, body: JSX.Element, extra: object = {}) => ({ size = box, label }: Svg) => (
  <svg width={size} height={size} viewBox={`0 0 ${box} ${box}`} fill="none" stroke="currentColor" stroke-width="1.8" {...extra} {...(label ? { role: 'img', 'aria-label': label } : { 'aria-hidden': true })}>{body}</svg>
)
export const Close = icon(18, <path d="M3 3l12 12M15 3L3 15" />, { 'stroke-width': 2.2, 'stroke-linecap': 'round' })
export const Plus = icon(14, <path d="M7 1.5v11M1.5 7h11" />, { 'stroke-width': 2.2, 'stroke-linecap': 'round' })
export const Down = icon(12, <path d="M2 4l4 4 4-4" />, { 'stroke-width': 2 })
export const Fold = icon(14, <path d="M12.5 2.5 8 7l4.5 4.5M6.5 2.5 2 7l4.5 4.5" />, { 'stroke-width': 1.9, 'stroke-linecap': 'round', 'stroke-linejoin': 'round' })
export const Dots = icon(18, <><circle cx="3" cy="9" r="1.7" /><circle cx="9" cy="9" r="1.7" /><circle cx="15" cy="9" r="1.7" /></>, { fill: 'currentColor', stroke: 'none' })
/** The bird. Its blue is lighter in the dark, whichever way that was chosen. */
export const Logo = ({ size = 26 }: { size?: number }) => <svg class="logo" width={size} height={size} viewBox="108 125 1010 1010" aria-hidden="true"><path fill-rule="evenodd" d="M487.9 483.6C490.3 336.1 605.2 189.4 762.1 189.4C860.5 189.4 933.4 237.9 983.6 321.6C999.6 328.5 1081.3 360.9 1087.6 364.4C1096.7 369.4 1104.4 375.9 1104.4 387.1C1104.4 396.8 1099.2 402 1093.1 407.1C1085.6 413.5 1044.7 438.3 1031.9 447.9C1007.1 466.5 992.4 488.6 992.4 520.1C992.4 560.1 993.4 599.9 993.4 640.1C993.4 726.6 981.9 805.6 935.1 880.4C864.3 993.7 715.3 1071.4 582.9 1071.4C467.4 1071.4 354.6 1008.3 309.4 899.6C362.6 925.4 399.2 939.1 460.1 939.1C601.6 939.1 750.6 848.2 750.6 699.9C750.6 551 596.1 512.5 487.9 483.6ZM783.9 374.6a50.2 50.2 0 1 0 100.4 0a50.2 50.2 0 1 0 -100.4 0Z" /><path d="M247.1 425.6C273.2 425.6 294.5 432.8 317.6 444.4C375.1 473.1 418.1 499.4 480.4 525.9C521.2 543.2 575.9 559.4 609.4 574.9C655.2 596.1 691.9 637.8 691.9 690.1C691.9 804.3 548.2 887.4 434.9 887.4C257.2 887.4 121.6 690.5 121.6 556.9C121.6 484 177.3 425.6 247.1 425.6Z" /></svg>
export const Text = icon(14, <path d="M1 3h12M1 7h12M1 11h7" />)
export const Check = icon(14, <><rect x="1" y="1" width="12" height="12" rx="3" /><path d="M4 7l2 2 4-4" /></>)
export const Person = icon(18, <><circle cx="9" cy="6.2" r="3" /><path d="M3 15.5c.6-3 3-4.5 6-4.5s5.4 1.5 6 4.5" /></>, { 'stroke-linecap': 'round' })
export const Speech = icon(14, <path d="M1.5 2h11v7.5H6L3 12.5V9.5H1.5z" />, { 'stroke-linejoin': 'round' })
export const Clip = icon(14, <path d="M12 6.5L7 11.4a3 3 0 0 1-4.3-4.3L7.6 2.3a2 2 0 0 1 2.9 2.9L5.9 9.7" />, { 'stroke-width': 1.7, 'stroke-linecap': 'round' })

/** Focuses something when it appears. */
export const focus = (el: HTMLElement | null) => { if (el && !el.dataset.met) { el.dataset.met = 'y'; el.focus({ preventScroll: true }); el.scrollIntoView?.({ block: 'nearest' }) } }

/** The browser's own dialog: it keeps the focus inside and gives it back. */
export function Dialog({ label, width, close, children, center, padded = true, alert, drop, dropText }: { label: string; width: number; close: () => void; children: ComponentChildren; center?: boolean; padded?: boolean; alert?: boolean; drop?: (files: File[]) => void; dropText?: string }) {
  const ref = useRef<HTMLDialogElement>(null)
  useLayoutEffect(() => { const d = ref.current!, start = d.querySelector<HTMLElement>('[data-met]'); d.showModal(); (start ?? d).focus({ preventScroll: true }); return () => d.close() }, [])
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
      <div class={'dlg' + (padded ? ' pad' : '')} style={`max-width:${width}px`}>{children}{over && <div class="drop"><span>{dropText}</span></div>}</div>
    </dialog>
  )
}

/** A small panel that closes on Escape and on a click elsewhere. */
export function Pop({ close, children, class: c = '', style }: { close: () => void; children: ComponentChildren; class?: string; style?: string }) {
  const ref = useRef<HTMLDivElement>(null)
  useEffect(() => {
    const away = (e: Event) => { const box = ref.current?.parentElement; if (box && !box.contains(e.target as Node)) close() }
    const key = (e: KeyboardEvent) => { if (e.key === 'Escape') { e.stopPropagation(); close(); ref.current?.parentElement?.querySelector<HTMLElement>('[aria-expanded]')?.focus() } }
    document.addEventListener('pointerdown', away, true)
    document.addEventListener('keydown', key, true)
    return () => { document.removeEventListener('pointerdown', away, true); document.removeEventListener('keydown', key, true) }
  }, [])
  return <div ref={ref} class={'pop ' + c} style={style}>{children}</div>
}

/** A text box that saves when it is left or on Enter, and Escape puts it back. */
export function Edit({ value, save, done, multiline, take: outer, ...rest }: { take?: (el: HTMLElement | null) => void; value: string; save: (v: string) => void; done?: () => void; multiline?: boolean } & Record<string, unknown>) {
  const [draft, set] = useState<string | null>(null)
  const el = useRef<HTMLInputElement & HTMLTextAreaElement>(null)
  const drop = useRef(false)
  const fit = () => { const t = el.current; if (multiline && t) { t.style.height = 'auto'; t.style.height = t.scrollHeight + 'px' } }
  useLayoutEffect(fit, [draft, value])
  useEffect(() => { if (!multiline) return; addEventListener('resize', fit); return () => removeEventListener('resize', fit) }, [])
  const Tag = (multiline ? 'textarea' : 'input') as unknown as FunctionComponent<Record<string, unknown>>
  return (
    <Tag class="field" {...rest} ref={(e: HTMLInputElement & HTMLTextAreaElement | null) => { el.current = e!; if (typeof outer === 'function') outer(e) }} value={draft ?? value} rows={multiline ? 1 : undefined}
      onInput={(e: Event) => set((e.target as HTMLInputElement).value.replace(/\n/g, ''))}
      onKeyDown={(e: KeyboardEvent) => {
        if (e.key === 'Enter' && !e.isComposing) { e.preventDefault(); el.current!.blur() }
        if (e.key === 'Escape' && (draft !== null || done)) { e.preventDefault(); e.stopPropagation(); drop.current = true; el.current!.blur() }
      }}
      onBlur={() => {
        const v = draft?.trim()
        if (v && v !== value && !drop.current) save(v)
        drop.current = false
        set(null); done?.()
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
export const Time = ({ at }: { at: string }) => <time class="hint" dateTime={at} title={new Date(at).toLocaleString()}>{when(at)}</time>

export const who = (a: { name: string; automated: boolean }) => a.automated ? a.name : 'You'
export const plural = (n: number, one: string) => `${n} ${one}${n === 1 ? '' : 's'}`

/**
 * For a small form: closes it when it is left while still empty, or untouched
 * when that is given. It waits for
 * the mouse button to come up, because closing moves what is below, and the
 * click would land on something else.
 */
export function useLeave<T extends HTMLElement>(close: () => void, untouched?: () => boolean) {
  const ref = useRef<T>(null), latest = useRef({ close, untouched })
  latest.current = { close, untouched }
  useEffect(() => {
    const el = ref.current!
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
  }, [])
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

/** Loads a part of the app the first time it is shown. */
export function later<P extends object>(load: () => Promise<FunctionComponent<P>>) {
  let part: FunctionComponent<P> | null = null, loading: Promise<void> | null = null
  const fetchPart = () => loading ??= load().then((c) => { part = c }, (e) => { loading = null; throw e })
  const Later: FunctionComponent<P> = (props) => {
    const [, again] = useState(0)
    const Part = part
    // Asks what was shown, not what is loaded: the part can arrive between the two, and the page would stay empty.
    useEffect(() => { if (!Part) fetchPart().then(() => again(1), () => location.reload()) }, [])
    return Part ? <Part {...props} /> : null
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
