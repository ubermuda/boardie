import { effect, signal } from '@preact/signals'
import { problem } from './store'

export const shownToast = signal<{ text: string; undo?: (() => void) | undefined; at?: string | undefined } | null>(null)
let timer: ReturnType<typeof setTimeout>

/** `at` names a change whose progress the message shows. */
export function toast(text: string, undo?: () => void, at?: string) {
  clearTimeout(timer)
  shownToast.value = { text, undo, at }
  timer = setTimeout(() => { shownToast.value = null }, undo ? 7000 : 4500)
}

effect(() => { if (problem.value) { toast(problem.value); problem.value = null } })
