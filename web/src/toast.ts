import { effect, signal } from '@preact/signals'
import { problem } from './store'

export const shownToast = signal<{ text: string; undo?: (() => void) | undefined; label: string; at?: string | undefined } | null>(null)
let timer: ReturnType<typeof setTimeout>

/** `at` names a change whose progress the message shows, and `label` what the button does when that isn't undoing. */
export function toast(text: string, undo?: () => void, at?: string, label = 'Undo') {
  clearTimeout(timer)
  shownToast.value = { text, undo, at, label }
  timer = setTimeout(() => { shownToast.value = null }, undo ? 7000 : 4500)
}

effect(() => { if (problem.value) { toast(problem.value); problem.value = null } })
