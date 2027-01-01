import { expect, test } from 'vitest'
import { parts } from './words'

test('marks the words that were searched for', () => {
  expect(parts('Fix the Roof tiles', 'roof tile')).toEqual(['Fix the ', 'Roof', ' ', 'tile', 's'])
  expect(parts('Nothing', 'roof')).toEqual(['Nothing'])
  // The longest one wins, and no character means anything else.
  expect(parts('roofing', 'ro roof')).toEqual(['', 'roof', 'ing'])
  expect(parts('a.c (b) \\ C++ “É” 😀', '. ( \\ + é 😀').filter((_, i) => i % 2)).toEqual(['.', '(', '\\', '+', '+', 'É', '😀'])
})
