import { effect, signal } from '@preact/signals'
import { problem } from './store'

/** What it is about, which picks its icon. */
export type Kind = 'archived' | 'back' | 'deleted' | 'link' | 'done' | 'problem'
export const shownToast = signal<{ text: string; kind: Kind; undo?: (() => void) | undefined; label: string; at?: string | undefined } | null>(null)
let timer: ReturnType<typeof setTimeout>

/** `at` names a change whose progress the message shows, and `label` what the button does when that isn't undoing. */
export function toast(text: string, kind: Kind, undo?: () => void, at?: string, label = 'Undo') {
  clearTimeout(timer)
  shownToast.value = { text, kind, undo, at, label }
  timer = setTimeout(() => { shownToast.value = null }, undo ? 7000 : 4500)
}

/** Browsers only offer the clipboard over HTTPS. Over plain HTTP, the old command takes the text from the event it causes. */
export async function copy(text: string) {
  if (navigator.clipboard) return navigator.clipboard.writeText(text)
  const put = (e: Event) => { e.preventDefault(); (e as ClipboardEvent).clipboardData?.setData('text/plain', text) }
  // Safari asks with the first one if there is anything to copy.
  const events = ['beforecopy', 'copy']
  for (const e of events) document.addEventListener(e, put, true)
  const ok = document.execCommand('copy')
  for (const e of events) document.removeEventListener(e, put, true)
  if (!ok) throw new Error()
}

effect(() => { if (problem.value) { toast(problem.value, 'problem'); problem.value = null } })
