import { afterEach, beforeEach, expect, test, vi } from 'vitest'
import { daysTo, dueText, later, today } from './due'

beforeEach(() => { today.value = '2026-12-30' })
afterEach(() => { vi.useRealTimers() })

test('what a card says about its date', () => {
  const says = (days: number) => dueText(later(today.value, days))
  expect([-400, -2, -1, 0, 1, 2, 6].map(says)).toEqual(['400 days late', '2 days late', '1 day late', 'Today', 'Tomorrow', 'Friday', 'Tuesday'])
  // The year is only there when it isn't clear.
  expect([7, 200].map(says)).toEqual(['Jan 6', 'Jul 18, 2027'])
})

test('a card that is done is never late', () => {
  expect(dueText('2026-12-28', true)).toBe('Dec 28')
  expect(dueText('2025-01-02', true)).toBe('Jan 2, 2025')
  expect(dueText('2026-12-30', true)).toBe('Today')
})

test('days are as long as each other, also when the clocks change', () => {
  today.value = '2027-03-13'
  expect(daysTo('2027-03-15')).toBe(2)
  expect(later('2027-10-30', 3)).toBe('2027-11-02')
  expect(later('2028-02-28', 1)).toBe('2028-02-29')
})

test('the day changes at midnight of this computer', async () => {
  vi.useFakeTimers({ now: new Date(2027, 0, 14, 23, 59, 50) })
  vi.resetModules()
  const again = await import('./due')
  expect(again.today.value).toBe('2027-01-14')
  expect(again.dueText('2027-01-14')).toBe('Today')
  vi.advanceTimersByTime(30_000)
  expect(again.dueText('2027-01-14')).toBe('1 day late')
})
