import { expect, test } from 'vitest'
import { land, shaken, type Pile } from './snow'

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

test('one bump is not a shake', () => {
  const hard = shaken()
  expect(hard(30, 0)).toBe(false)
  expect(hard(30, 20)).toBe(false) // still the same one
  expect(hard(5, 300)).toBe(false)
  expect(hard(30, 1500)).toBe(false)
  expect(hard(20, 1700)).toBe(true)
})
