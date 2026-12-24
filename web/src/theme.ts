import { signal } from '@preact/signals'

export type Theme = 'system' | 'light' | 'dark'
// index.html reads the same value before the first paint.
export const theme = signal<Theme>((localStorage.getItem('theme') as Theme) ?? 'system')
export function setTheme(t: Theme) {
  theme.value = t
  document.documentElement.dataset.theme = t
  localStorage.setItem('theme', t)
}
