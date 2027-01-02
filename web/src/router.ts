import { signal } from '@preact/signals'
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

/** What the board is filtered by. Its address has that. An open card doesn't have it in its own, so there only the history does. */
const kept = (): Pick[] => { const there = read(location.search); return there.length ? there : history.state?.filter ?? [] }
export const filter = signal<Pick[]>(typeof location === 'undefined' ? [] : kept())
/** The same, a moment later: what doesn't fit fades out first. Lists go by this one. */
export const showing = signal(filter.peek())
/** New cards that stay until the filter changes, whether they fit or not. */
export const staying = signal<string[]>([])
function filterBy(all: Pick[]) { filter.value = showing.value = all; staying.value = [] }
/** Whether two addresses lead to the same board, which then stays filtered. The store knows. */
export const together = { ask: (_a: string, _b: string) => false }

export function go(to: string, replace = false, through?: Walk) {
  if (to === path.value) return
  if (!together.ask(to, path.value)) filterBy([])
  history[replace ? 'replaceState' : 'pushState']({ inApp: true, walk: through, filter: filter.value }, '', to)
  path.value = to
  walk.value = through
  viewing.value = undefined
}

/** Shows a better address for the same page. That of a board also has its filter. */
export function rename(to: string, filtered = false) {
  history.replaceState({ ...history.state, filter: filter.peek() }, '', to + (filtered ? written(filter.peek()) : ''))
  path.value = to
}

/** Goes back when that stays in the app, or to an address when it doesn't. */
export function back(to: string) {
  if (history.state?.inApp) history.back()
  else go(to, true)
}

if (typeof window !== 'undefined') {
  window.addEventListener('popstate', () => { path.value = location.pathname; viewing.value = history.state?.file; walk.value = history.state?.walk; filterBy(kept()) })
  // Plain clicks on links inside the app don't load a new page.
  document.addEventListener('click', (e) => {
    const a = (e.target as Element).closest?.('a')
    if (!a || e.defaultPrevented || e.button || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey || a.target || a.origin !== location.origin || a.hasAttribute('data-plain')) return
    e.preventDefault()
    go(a.pathname)
  })
}
