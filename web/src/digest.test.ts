import { readFileSync } from 'node:fs'
import { expect, it } from 'vitest'
import { actorsOf, byKind, digest, span, told, type Fact } from './digest'
import type { Line, Place } from './recap'

const doing = { id: 'l2', name: 'Doing', color: 'amber' }, done = { id: 'l3', name: 'Done', color: 'lime' }
let at = 0
/** What was done, the first thing first. */
const did = (...all: [card: string, did: string, place?: Place, actor?: string][]): Line[] =>
  all.map(([card, did, place, name = 'Claude']) => ({ seq: ++at, card: card || undefined, title: card, actor: { name, automated: true }, did, at: new Date(++at * 1000).toISOString(), gone: did.startsWith('deleted this'), place: place ?? (did.startsWith('moved') ? { id: '', name: did.split(' ').at(-1)!, color: 'none' } : undefined) })).reverse()
const say = (f: Fact) => f.text + (f.place ? ` [${f.place.name}]` : '')
const facts = (...all: string[]) => digest(did(...all.map((d) => ['a', d] as [string, string]))).cards[0]!.facts.map(say)

it('puts the most important thing first, whatever came last', () => {
  const [card] = digest(did(['a', 'added this card', doing], ['a', 'commented'], ['a', 'ticked “x”'], ['a', 'moved this card to Done', done], ['a', 'renamed this card from “y”'], ['a', 'commented'])).cards
  expect(card!.facts.map(say)).toEqual(['moved to [Done]', 'added to [Doing]', '2 comments', '1 item ticked', 'renamed'])
  expect(card!.kinds).toEqual(['moved', 'new'])
})

it('tells how it ended', () => {
  expect(facts('ticked “x”', 'unticked “x”', 'ticked “y”')).toEqual(['1 item ticked', '1 item unticked'])
  expect(facts('added a description', 'changed the description')).toEqual(['description added'])
  expect(facts('added a description', 'removed the description')).toEqual(['description removed'])
  expect(facts('moved this card to Doing', 'moved this card to Done')).toEqual(['moved to [Done]'])
  expect(facts('archived this card', 'restored this card')).toEqual(['restored'])
})

it('tells apart what is removed', () => {
  expect(facts('removed the item “x”', 'removed the checklist x', 'removed plan.pdf', 'removed notes.txt')).toEqual(['1 item removed', '1 checklist removed', '2 files removed'])
  expect(facts('removed Linda from this card')).toEqual(['removed Linda from this card'])
})

it('counts links apart from files', () => {
  expect(facts('added the link “a”', 'added the link “b”', 'removed the link “a”', 'removed a.png')).toEqual(['2 links added', '1 link removed', '1 file removed'])
})

it('knows every line the server writes about a card, and shows others as they are', () => {
  const go = ['boards/cards.go', 'boards/links.go', 'attachments/attachments.go'].map((f) => readFileSync(`../internal/${f}`, 'utf8')).join('\n')
  const lines = [...go.matchAll(/"((?:added|renamed|changed|removed|moved|archived|restored|ticked|unticked|commented|edited|deleted|attached)\b[^"]*)"/g)].map((m) => m[1]!)
  expect(lines.length).toBeGreaterThan(18)
  expect(lines.filter((l) => !told(l + ' “x”') && !told(l + '“x”'))).toEqual([])
  expect(facts('painted it blue')).toEqual(['painted it blue'])
})

it('groups cards by what happened, with the furthest list first', () => {
  const { cards, board } = digest(did(['a', 'moved this card to Doing', doing], ['b', 'moved this card to Done', done], ['c', 'added this card', doing], ['c', 'commented'], ['d', 'commented'], ['e', 'ticked “x”'], ['f', 'commented'], ['f', 'archived this card'], ['', 'added the list Ideas']))
  expect(byKind(cards, ['l1', 'l2', 'l3']).map((g) => `${g.text} ${g.place?.name ?? ''}: ${g.cards.map((c) => c.id)}`)).toEqual([
    '1 card moved to Done: b', '1 card moved to Doing: a', '1 new card : c', '1 card archived : f', '1 card with new comments : d', '1 card with small edits : e',
  ])
  expect(board.map((l) => l.did)).toEqual(['added the list Ideas'])
})

it('keeps the authors in the order they came', () => {
  expect(actorsOf(did(['a', 'commented', , 'Rota'], ['a', 'commented', , 'Claude'], ['a', 'commented', , 'Rota'])).map((a) => a.name)).toEqual(['Rota', 'Claude'])
})

it('says when it was', () => {
  const now = new Date(2026, 5, 10, 14, 30).getTime(), on = (day: number, hour: number) => span(new Date(2026, 5, day, hour).toISOString(), now)
  expect([on(10, 14), on(10, 9), on(9, 23), on(8, 23)]).toEqual(['Last hour', 'Earlier today', 'Yesterday', 'Earlier'])
})

it('says what was written and edited', () => {
  const notes = (...all: [did: string, comment?: string, excerpt?: string][]) => digest(all.map(([d, comment, excerpt]) => ({ ...did(['a', d])[0]!, comment, excerpt })).reverse()).cards[0]!.notes
  expect(notes(['commented', '1', 'One'], ['commented', '2', 'Two'], ['edited a comment by Claude', '1', 'One and a half'])).toEqual([{ quote: 'One and a half' }, { quote: 'Two' }])
  // What is gone isn't shown.
  expect(notes(['commented', '1', 'One'], ['commented', '2', 'Two'], ['deleted a comment by Claude', '1'])).toEqual([{ quote: 'Two' }])
  expect(notes(['commented', '1', 'One'], ['deleted a comment by Claude', '1'])).toEqual([{ text: 'deleted again' }])
  expect(notes(['edited a comment by Rota', '1', 'One'], ['deleted a comment by Rota', '1'])).toEqual([{ text: 'deleted a comment by Rota' }])
  // From before events had it.
  expect(notes(['commented'])).toEqual([])
  expect(notes(['ticked “x”'], ['unticked “x”'], ['renamed this card from “a”'], ['renamed this card from “b”'], ['added a description', , 'Every day'], ['changed the description', , 'Twice a day'])).toEqual([
    { text: 'description added', quote: 'Twice a day' }, { text: 'renamed from “a”' }, { text: 'unticked “x”' },
  ])
  expect(notes(['added “x” to Steps'], ['added “y” to Steps'], ['ticked “x”'])).toEqual([{ text: 'ticked “x”' }, { text: 'added “y” to Steps' }])
  expect(notes(['moved this card to Done'], ['commented', '1', 'One'])).toEqual([])
})
