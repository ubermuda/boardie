import { expect, test } from 'vitest'
import { around } from './around'

test('the cards before and after one, without those that are gone', () => {
  const ids = ['a', 'b', 'c', 'd'], but = (...gone: string[]) => (x: string) => gone.includes(x)
  expect(around(ids, 'b', but())).toEqual({ at: 1, of: 4, before: 'a', after: 'c' })
  expect(around(ids, 'a', but())).toEqual({ at: 0, of: 4, before: undefined, after: 'b' })
  expect(around(ids, 'b', but('a', 'c'))).toEqual({ at: 0, of: 2, before: undefined, after: 'd' })
  // The open one counts, also when it was just archived.
  expect(around(ids, 'd', but('d'))).toEqual({ at: 3, of: 4, before: 'c', after: undefined })
})
