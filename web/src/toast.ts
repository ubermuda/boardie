import { effect, signal } from '@preact/signals'
import { problem } from './store'

export const shownToast = signal<{ text: string; undo?: () => void } | null>(null)
let timer: ReturnType<typeof setTimeout>

export function toast(text: string, undo?: () => void) {
  clearTimeout(timer)
  shownToast.value = undo ? { text, undo } : { text }
  timer = setTimeout(() => { shownToast.value = null }, undo ? 7000 : 4500)
}

effect(() => { if (problem.value) { toast(problem.value); problem.value = null } })
