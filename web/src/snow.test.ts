import { expect, test, vi } from 'vitest'
import type { Pile } from './snow'

vi.stubGlobal('localStorage', { getItem: () => null })
const { land } = await import('./snow')

test('snow spreads over the list, and never gets higher than there is room for', () => {
  const pile: Pile = { h: [], now: [] }
  land(pile, 50, 100, 30)
  expect(pile.h.filter((x) => x > 0).length).toBeGreaterThan(5)
  for (let i = 0; i < 5000; i++) land(pile, i % 100, 100, 10)
  expect(pile.h).toHaveLength(100)
  expect(Math.max(...pile.h)).toBeLessThan(16)
  expect(pile.h[50]).toBeGreaterThan(6)
  expect(pile.h[0]).toBeLessThan(6)
})
