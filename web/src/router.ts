import { batch, signal } from '@preact/signals'
import { type Pick, read, written } from './filters'

export const path = signal(typeof location === 'undefined' ? '/' : location.pathname)

/** How signing in went in the command line tool, which ends at /sign-in. */
export const fromCli = typeof location === 'undefined' ? null : new URLSearchParams(location.search).get('cli')

/** The attachment that is shown over its card. It is only in the history, so that going back leads to the card. */
export const viewing = signal<string | undefined>(typeof history === 'undefined' ? undefined : history.state?.file)
export function view(file: string) {
  history.pushState({ ...history.state, inApp: true, file }, '')
  viewing.value = file
}

/** The cards that an open card is one of, in the order they had when the first was opened, and the name of their list. Without one they are from For you. Search can also have `old` cards, from the archive. It is in the history, so a reload keeps it. */
export interface Walk { ids: string[]; list?: string; old?: boolean }
export const walk = signal<Walk | undefined>(typeof history === 'undefined' ? undefined : history.state?.walk)
export function setWalk(w: Walk) {
  history.replaceState({ ...history.state, walk: w }, '')
  walk.value = w
}

/** The view that is open, by its ID, or by how the address calls it until that is known. An open card doesn't have it in its own address, so there only the history does. */
export const inView = signal<string | undefined>()
/** What the board is filtered by instead of what the view says, or without one. The address of the board has that too. */
export const own = signal<Pick[] | undefined>()
/** What the lists still show after the filter has changed: what doesn't fit fades out first. */
export const old = signal<Pick[] | undefined>()
/** New cards that stay until the filter changes, whether they fit or not. */
export const staying = signal<string[]>([])
type Sifted = [view: string | undefined, own: Pick[] | undefined]
const called = (to: string) => { const s = to.split('/')[3]; try { return s && decodeURIComponent(s) } catch { return s } }
const kept = (): Sifted => { const s = history.state, { search, pathname } = location, there = read(search); return [s?.view ?? called(pathname), there.length || search === '?all' ? there : s?.filter] }
/** What the store knows about two addresses: whether they lead to the same board, which is 2 when one of them is of a card on it. Then it stays filtered. */
export const together = { ask: (_a: string, _b: string) => 0 }
const clear = (change: () => void) => batch(() => { change(); old.value = undefined; staying.value = [] })
/** Shows the same board with another filter. filter.tsx lets the cards glide, once it has loaded. */
export const sift = { to: clear }
const set = ([v, o]: Sifted) => { inView.value = v; own.value = o }
if (typeof location !== 'undefined') set(kept())

/** `by` is what the board is filtered by there. */
export function go(to: string, replace = false, through?: Walk, by?: Pick[]) {
  const same = together.ask(to, path.value), here = to === path.value
  if (here && (same !== 1 || !own.value)) return
  // All at once, or a view would be looked for on the board before.
  batch(() => {
    if (same < 2) (same ? sift.to : clear)(() => set([called(to), by]))
    history[replace || here ? 'replaceState' : 'pushState']({ inApp: true, walk: through, view: inView.value, filter: own.value }, '', to)
    path.value = to
    walk.value = through
    viewing.value = undefined
  })
}

/** Shows a better address for the same page. That of a board also has its filter. */
export function rename(to: string, filter?: Pick[]) {
  history.replaceState({ ...history.state, view: inView.peek(), filter: own.peek() }, '', to + (filter ? written(filter) || '?all' : ''))
  path.value = to
}

/** Goes back when that stays in the app, or to an address when it doesn't. */
export function back(to: string) {
  if (history.state?.inApp) history.back()
  else go(to, true)
}

if (typeof window !== 'undefined') {
  window.addEventListener('popstate', () => {
    const to = location.pathname;
    (together.ask(to, path.value) === 1 ? sift.to : clear)(() => { set(kept()); path.value = to; viewing.value = history.state?.file; walk.value = history.state?.walk })
  })
  // Plain clicks on links inside the app don't load a new page.
  document.addEventListener('click', (e) => {
    const a = (e.target as Element).closest?.('a')
    if (!a || e.defaultPrevented || e.button || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey || a.target || a.origin !== location.origin || a.hasAttribute('data-plain')) return
    e.preventDefault()
    go(a.pathname)
  })
}
