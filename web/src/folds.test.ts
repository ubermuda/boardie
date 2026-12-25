import { beforeEach, expect, it, vi } from 'vitest'
import type { List } from './types'

let kept: Map<string, string>
const list = (id: string, collapsed = false) => ({ id, boardId: 'b', collapsed }) as List
const open = async () => { vi.resetModules(); return import('./folds') }

beforeEach(() => {
  kept = new Map()
  vi.stubGlobal('localStorage', { getItem: (k: string) => kept.get(k) ?? null, setItem: (k: string, v: string) => { kept.set(k, v) } })
})

it('starts as the board has it, and then goes its own way', async () => {
  let f = await open()
  expect(f.folded(list('x', true)).collapsed).toBe(true)
  f.settle('b', [list('x', true), list('y')])
  // Changed elsewhere.
  expect(f.folded(list('x', false)).collapsed).toBe(true)
  expect(f.folded(list('y', true)).collapsed).toBe(false)
  f.fold(list('x', true), false)
  f = await open()
  expect(f.folded(list('x', true)).collapsed).toBe(false)
  expect(f.folded(list('new', true)).collapsed).toBe(true)
})

it('works when nothing can be kept, or what was kept is broken', async () => {
  kept.set('collapsed:b', '[1')
  vi.stubGlobal('localStorage', { getItem: (k: string) => kept.get(k), setItem: () => { throw new Error('no') } })
  const f = await open()
  f.fold(list('x'), true)
  expect(f.folded(list('x')).collapsed).toBe(true)
})
