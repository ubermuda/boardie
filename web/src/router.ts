import { signal } from '@preact/signals'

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

export function go(to: string, replace = false, through?: Walk) {
  if (to === path.value) return
  history[replace ? 'replaceState' : 'pushState']({ inApp: true, walk: through }, '', to)
  path.value = to
  walk.value = through
  viewing.value = undefined
}

/** Shows a better address for the same page. */
export function rename(to: string) {
  history.replaceState(history.state, '', to)
  path.value = to
}

/** Goes back when that stays in the app, or to an address when it doesn't. */
export function back(to: string) {
  if (history.state?.inApp) history.back()
  else go(to, true)
}

if (typeof window !== 'undefined') {
  window.addEventListener('popstate', () => { path.value = location.pathname; viewing.value = history.state?.file; walk.value = history.state?.walk })
  // Plain clicks on links inside the app don't load a new page.
  document.addEventListener('click', (e) => {
    const a = (e.target as Element).closest?.('a')
    if (!a || e.defaultPrevented || e.button || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey || a.target || a.origin !== location.origin || a.hasAttribute('data-plain')) return
    e.preventDefault()
    go(a.pathname)
  })
}
