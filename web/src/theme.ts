import { signal } from '@preact/signals'

export type Theme = 'system' | 'light' | 'dark'
// index.html reads the same value before the first paint.
export const theme = signal<Theme>((localStorage.getItem('theme') as Theme) ?? 'system')
/** What is around an installed app has the color of the bar, in the theme picked here. index.html does the same at the start. */
const frame = (t: Theme) => { for (const m of document.querySelectorAll<HTMLMetaElement>('[data-theme-color]')) m.media = t === 'system' ? `(prefers-color-scheme: ${m.dataset.themeColor})` : m.dataset.themeColor === t ? 'all' : 'not all' }
export function setTheme(t: Theme) {
  theme.value = t
  const turn = () => { document.documentElement.dataset.theme = t; frame(t) }
  // The browser fades from a picture of the page, so it doesn't matter how much is on it.
  if (document.startViewTransition && !matchMedia('(prefers-reduced-motion: reduce)').matches) document.startViewTransition(turn).ready.catch(() => {}) // Another click can cut it short.
  else turn()
  localStorage.setItem('theme', t)
}
