import { expect, test } from 'vitest'
import { begins, read, type Values, withOp } from './typed'

const values: Values = {
  label: [{ p: 'label=bug', names: ['bug'] }, { p: 'label=bug:frontend', names: ['bug:frontend'] }, { p: 'label=beta', names: ['beta'] }],
  assignee: [{ p: 'person=me', names: ['@me'] }, { p: 'person=1', names: ['Linda Park'], also: ['Linda'] }, { p: 'person=2', names: ['claude'] }, { p: 'person=3', names: ['claude'] }, { p: 'person=nobody', names: ['nobody'] }],
  due: [{ p: 'due=late', names: ['late'] }, { p: 'due=soon', names: ['soon'] }],
  board: [{ p: 'board=b1', names: ['Summer trip', 'TRIP'] }, { p: 'board=b2', names: ['boardie'] }],
}
const at = (q: string) => read(q, values)

test('words stay words', () => {
  expect(at('fix  the roof')).toMatchObject({ picks: [], live: undefined, words: 'fix the roof' })
  expect(at('me@example.com xlabel:bug').picks).toEqual([])
})
test('a whole value is taken once a space follows it', () => {
  expect(at('export label:bug')).toMatchObject({ picks: [], live: { op: 'label', text: 'bug', picks: ['label=bug'] }, words: 'export' })
  expect(at('export Label:BETA ')).toMatchObject({ picks: ['label=beta'], live: undefined, words: 'export' })
  expect(at('due:late board:trip export')).toMatchObject({ picks: ['due=late', 'board=b1'], left: 'export', words: 'export' })
})
test('me is whoever is looking, unless somebody is called that', () => {
  expect(at('@me ').picks).toEqual(['person=me'])
  expect(at('assignee:@me ').picks).toEqual(['person=me'])
  expect(at('assignee:me ')).toMatchObject({ picks: [], odd: [['assignee', 'me']] })
  expect(at('@').live).toMatchObject({ op: 'assignee', short: true, text: '' })
  expect(at('@linda export')).toMatchObject({ picks: ['person=1'], words: 'export' })
  // Two agents with one name are both meant.
  expect(at('assignee:claude ').picks).toEqual(['person=2', 'person=3'])
})
test('a name can have spaces, with quotes or without', () => {
  expect(at('board:"Summer trip" export')).toMatchObject({ picks: ['board=b1'], words: 'export' })
  expect(at('board:"Summer tr').live).toMatchObject({ text: 'Summer tr', picks: [] })
  expect(at('board:summer t').live).toMatchObject({ text: 'summer t', picks: [] })
  expect(at('board:summer trip').live).toMatchObject({ picks: ['board=b1'] })
  expect(at('board:summer trip export')).toMatchObject({ picks: ['board=b1'], words: 'export' })
  expect(at('assignee:linda park ').picks).toEqual(['person=1'])
  // It waits for what comes next, because something longer starts the same.
  expect(at('assignee:linda ').live).toMatchObject({ picks: ['person=1'] })
})
test('a name that nothing has stays, and isn’t searched for', () => {
  expect(at('label:nope export')).toMatchObject({ picks: [], odd: [['label', 'nope']], left: 'label:nope export', words: 'export' })
  expect(at('label: export')).toMatchObject({ picks: [], odd: [], words: 'export' })
})
test('operators complete', () => {
  expect([begins('la'), begins('fix the b'), begins('xyz'), begins('fix '), begins('')]).toEqual(['label', 'board', undefined, undefined, undefined])
  expect(withOp('fix la', 'label')).toBe('fix label:')
  expect(withOp('fix', 'due')).toBe('fix due:')
  expect(withOp('fix label:b', 'due', at('fix label:b').live)).toBe('fix due:')
  expect(withOp('', 'board')).toBe('board:')
})
