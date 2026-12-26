// @vitest-environment jsdom
import { expect, it } from 'vitest'
import { along } from './archive'

const list = (count: number, earlier: number, ...earlierNames: string[]) => along({ type: 'list', count, earlier, earlierNames })

it('counts and names the cards that were archived before their list', () => {
  expect(list(3, 1, 'Buy paint')).toBe('Its 3 cards go too. 1 was archived earlier: “Buy paint”. This can’t be undone.')
  expect(list(3, 2, 'A', 'B')).toBe('Its 3 cards go too. 2 were archived earlier: “A” and “B”. This can’t be undone.')
  expect(list(14, 12, 'A', 'B', 'C')).toBe('Its 14 cards go too. 12 were archived earlier: “A”, “B”, “C”, and 9 more. This can’t be undone.')
  expect(list(2, 2, 'A', 'B')).toContain('All of them were archived earlier')
  expect(list(1, 1, 'A'.repeat(70))).toBe(`Its 1 card goes too. It was archived earlier: “${'A'.repeat(60)}…”. This can’t be undone.`)
})

it('says less when there is less to say', () => {
  expect(list(2, 0)).toBe('Its 2 cards go too. This can’t be undone.')
  expect(list(0, 0)).toBe('This can’t be undone.')
  expect(along({ type: 'card', count: 0, earlier: 0 })).toBe('This can’t be undone.')
})
