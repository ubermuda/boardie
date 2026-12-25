// Which lists are collapsed is kept in each browser, because a phone and a
// computer have very different room. A list this browser hasn't shown before
// starts as the board has it.
import { signal } from '@preact/signals'
import type { List } from './types'

type Folds = Readonly<Record<string, boolean>>
const all = new Map<string, ReturnType<typeof signal<Folds>>>()
const prefix = 'collapsed:'

function kept(board: string): Folds {
  try {
    const f = JSON.parse(localStorage.getItem(prefix + board)!)
    return f && typeof f === 'object' && !Array.isArray(f) ? f : {}
  } catch { return {} }
}

const of = (board: string) => {
  let s = all.get(board)
  if (!s) all.set(board, s = signal<Folds>(kept(board)))
  return s as { value: Folds; peek(): Folds }
}

function keep(board: string, more: Folds) {
  const now = of(board).value = { ...of(board).peek(), ...more }
  try { localStorage.setItem(prefix + board, JSON.stringify(now)) } catch { /* full, or not allowed */ }
}

export const folded = (l: List): List => {
  const here = of(l.boardId).value[l.id]
  return here === undefined || here === l.collapsed ? l : { ...l, collapsed: here }
}

export const fold = (l: List, collapsed: boolean) => keep(l.boardId, { [l.id]: collapsed })

/** From now on these lists stay as they are here, whatever happens elsewhere. */
export function settle(board: string, lists: List[]) {
  const known = of(board).peek(), fresh = lists.filter((l) => known[l.id] === undefined)
  if (fresh.length) keep(board, Object.fromEntries(fresh.map((l) => [l.id, l.collapsed])))
}

// Other tabs of the same browser follow.
globalThis.window?.addEventListener('storage', (e) => {
  if (e.key?.startsWith(prefix)) { const board = e.key.slice(prefix.length); if (all.has(board)) of(board).value = kept(board) }
})
