import { beforeEach, expect, test } from 'vitest'
import { today } from './due'
import { dueOf, fits, given, hits, picksOf, place, read, viewOf, written } from './filters'
import type { Card } from './types'

beforeEach(() => { today.value = '2026-12-30' })
const card = (x: Partial<Card>) => x as Card
const by = (search: string, c: Partial<Card>, due = '', who?: string) => fits(read(search), card(c), due, who)

test('what an address says, and the same address again', () => {
  const all = '?label=bug&label=area:hosted&labels=all&person=nobody&due=late'
  expect(read(all)).toEqual(['label=bug', 'label=area:hosted', 'labels=all', 'person=nobody', 'due=late'])
  expect(written(read(all))).toBe(all)
  expect(written([])).toBe('')
  // A name can have anything in it.
  expect(read(written(['label=a & b=c: d?']))).toEqual(['label=a & b=c: d?'])
})
test('what an address can’t say is left out', () => {
  expect(read('?label=&due=never&labels=some&page=2&person&label=bug&label=bug')).toEqual(['label=bug'])
})
test('a name also finds its values, and a value only itself', () => {
  expect(by('?label=bug', { labels: ['bug:frontend'] })).toBe(true)
  expect(by('?label=bug:frontend', { labels: ['bug'] })).toBe(false)
  expect(by('?label=bug', { labels: ['bugs'] })).toBe(false)
  expect(by('?label=bug', {})).toBe(false)
})
test('any of a kind, and every kind', () => {
  const me = { automated: false, name: 'Sam', personId: 'p1' }
  expect(by('?label=bug&label=beta', { labels: ['beta'] })).toBe(true)
  expect(by('?label=bug&label=beta&labels=all', { labels: ['beta'] })).toBe(false)
  expect(by('?label=bug&label=beta&labels=all', { labels: ['beta', 'bug'] })).toBe(true)
  expect(by('?label=beta&person=p1', { labels: ['beta'] })).toBe(false)
  expect(by('?label=beta&person=p1&person=nobody', { labels: ['beta'] })).toBe(true)
  expect(by('?label=beta&person=p1', { labels: ['beta'], assignee: me })).toBe(true)
  // An agent isn't the person it works for.
  expect(by('?person=p1', { assignee: { ...me, automated: true, agentId: 'a1' } })).toBe(false)
  // Me is whoever is looking, so a link means the cards of the one who opens it.
  expect(by('?person=me', { assignee: me }, '', 'p1')).toBe(true)
  expect(by('?person=me', { assignee: me }, '', 'p2')).toBe(false)
  expect(by('?person=p1', { assignee: me }, '', 'p2')).toBe(true)
  expect(by('?person=me', {}, '', 'p2')).toBe(false)
  expect(by('?due=late&due=soon', {}, 'soon')).toBe(true)
  expect(by('?due=late', {}, 'soon')).toBe(false)
  expect(by('', {})).toBe(true)
})
test('late and soon are what the color of a date says', () => {
  const due = (day: string | undefined, done = false) => dueOf(card({ due: day }), done, 7)
  expect([due('2026-12-29'), due('2026-12-30'), due('2027-01-06'), due('2027-01-07'), due(undefined)]).toEqual(['late', 'soon', 'soon', '', ''])
  expect(due('2026-12-29', true)).toBe('')
})
test('what a new card gets', () => {
  const gets = (search: string) => given(read(search))
  expect(gets('?label=bug&person=p1&due=late')).toEqual({ labels: ['bug'], person: 'p1' })
  expect(gets('?label=bug&label=beta&person=nobody')).toEqual({ labels: [], person: undefined })
  expect(gets('?label=bug&label=beta&labels=all&person=p1&person=p2')).toEqual({ labels: ['bug', 'beta'], person: undefined })
})
test('words are in the title, or wherever the server found them', () => {
  const c = { id: 'c1', boardId: 'b1', title: 'Export a board' }
  expect(by('?text=BOARD+exp', c)).toBe(true)
  expect(by('?text=board+slow', c)).toBe(false)
  hits.value = new Map([[place('b1', 'board slow'), new Set(['c1'])]])
  expect(by('?text=Board+slow', c)).toBe(true)
  expect(by('?text=Board+slow&label=bug', c)).toBe(false)
  expect(by('?text=Board+slow', { ...c, boardId: 'b2' })).toBe(false)
  hits.value = new Map()
  const all = read('?label=bug&text=board+slow')
  expect(picksOf(viewOf(all))).toEqual(all)
})
