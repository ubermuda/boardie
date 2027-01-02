import { beforeEach, describe, expect, it, vi } from 'vitest'
import { archiveBoard, archiveCard, assignCard, between, createCard, moveCard, newId, renameCard, spot, updateBoard } from './actions'
import { aboutToMove, boardID, boardPath, cardID, cardPath, changes, internals, lastCards, loadBoard, loadBoards, loadMine, loadOlder, filter, online, opened, openPath, openView, problem, session, shownBoard, shownBoards, shownCard, shownMine, shared, signs, until, working, writing, wrote } from './store'
import './arrange'
import { createView, deleteView, saveView, taken } from './views'
import { arrange } from './drag'
import { go, inView, own, path, staying } from './router'
import { shownToast } from './toast'
import type { Card, Event, List } from './types'

const card = (id: string, listId: string, position: string, title = id): Card =>
  ({ id, listId, boardId: 'b', title, position, hasDescription: false, itemsDone: 0, itemsTotal: 0, comments: 0, attachments: 0, createdAt: '' }) as Card
const view = (seq = 1) => ({
  seq, board: { id: 'b', name: 'Board', color: 'blue', createdAt: '', labels: [], views: [] },
  people: [], lists: [{ id: 'l1', name: 'One', position: 'a0' }, { id: 'l2', name: 'Two', position: 'a1' }].map((l) => ({ ...l, boardId: 'b', color: 'none', cardLimit: 0, collapsed: false })),
  cards: [card('x', 'l1', 'a0'), card('y', 'l1', 'a1'), card('z', 'l2', 'a0')],
}) as unknown as Parameters<typeof internals.keepBoard>[0]
const event = (seq: number, value: Card | undefined, id = value!.id): Event =>
  ({ seq, type: 'card.updated', boardId: 'b', cardId: id, actor: { name: 'Owner', automated: false }, at: '', changes: [{ kind: 'card', id, value }] }) as unknown as Event

const shown = () => Object.fromEntries([...shownBoard('b').value!.cards].map(([l, cs]) => [l, cs.map((c) => c.title)]))
type Reply = { status?: number; seq?: number; body?: unknown } | 'unreachable'
let sent: { method: string; path: string; body: unknown }[], replies: Reply[]
const settle = () => new Promise((r) => setTimeout(r, 5))

beforeEach(() => {
  internals.reset()
  shownToast.value = null
  sent = []; replies = []
  vi.stubGlobal('fetch', async (path: string, init: RequestInit) => {
    sent.push({ method: init.method!, path: path.replace('/api/v1', ''), body: init.body && JSON.parse(init.body as string) })
    const r = replies.shift() ?? {}
    if (r === 'unreachable') throw new TypeError('failed')
    return new Response(r.body ? JSON.stringify(r.body) : null, { status: r.status ?? (r.body ? 200 : 204), headers: r.seq ? { 'Boardie-Seq': String(r.seq) } : {} })
  })
  internals.keepBoard(view())
})

describe('the order of the boards', () => {
  const all = () => shownBoards.value!.map((b) => b.name).join(' ')
  const moved = (seq: number, places: Record<string, number>) => internals.apply({ seq, type: 'boards.sorted', actor: { name: 'Owner', automated: false }, at: '', changes: Object.entries(places).map(([id, place]) => ({ kind: 'place', id, value: { place } })) } as unknown as Event)
  beforeEach(async () => {
    replies = [{ body: ['one', 'two', 'three'].map((name, i) => ({ id: name, name, code: name, color: 'blue', createdAt: '' + i, cardsPerList: [], people: [], role: 'admin' })) }]
    await loadBoards()
    sent = []
  })

  it('shows at once, and stays when the server has it', async () => {
    replies = [{ seq: 9 }]
    arrange.move!('three', 1)
    expect(all()).toBe('one three two')
    await settle()
    expect(sent).toEqual([{ method: 'POST', path: '/boards/three/move', body: { after: 'one' } }])
    expect(all()).toBe('one three two')
    moved(9, { one: 1, three: 2, two: 3 })
    expect(all()).toBe('one three two')
  })

  it('goes back when saving fails', async () => {
    replies = [{ status: 500 }]
    arrange.move!('three', 0)
    expect(all()).toBe('three one two')
    await settle()
    expect(all()).toBe('one two three')
  })

  it('follows another device, and leaves new boards last', () => {
    moved(9, { three: 1, two: 2 })
    expect(all()).toBe('three two one')
  })
})

describe('changes by the person', () => {
  it('show at once and stay until the stream has them', async () => {
    replies = [{ seq: 5 }]
    moveCard('b', 'x', 'l2', 1)
    expect(shown()).toEqual({ l1: ['y'], l2: ['z', 'x'] })
    await settle()
    expect(sent).toEqual([{ method: 'POST', path: '/cards/x/move', body: { listId: 'l2' } }])
    internals.apply(event(4, card('y', 'l1', 'a1', 'y2')))
    expect(shown()).toEqual({ l1: ['y2'], l2: ['z', 'x'] })
    internals.apply(event(5, card('x', 'l2', 'a1')))
    expect(shown()).toEqual({ l1: ['y2'], l2: ['z', 'x'] })
  })

  it('go back when saving fails, and say so', async () => {
    replies = [{ status: 422, body: { detail: 'Too long.' } }]
    renameCard('x', 'new')
    expect(shown().l1).toEqual(['new', 'y'])
    await settle()
    expect(shown().l1).toEqual(['x', 'y'])
    expect(shownToast.value?.text).toBe('The title wasn’t saved. Too long.')
  })

  it('show who a card is assigned to, by the name they have now', async () => {
    const linda = { automated: false, name: 'Linda', personId: 'p1' }, who = () => shownBoard('b').value!.cards.get('l1')![0]!.assignee
    replies = [{ seq: 5 }]
    assignCard('x', linda)
    expect(who()?.name).toBe('Linda')
    await settle()
    expect(sent).toEqual([{ method: 'PATCH', path: '/cards/x', body: { assignee: 'p1' } }])
    internals.apply(event(5, { ...card('x', 'l1', 'a0'), assignee: linda }))
    internals.apply({ seq: 6, type: 'person.updated', actor: linda, at: '', changes: [{ kind: 'person', id: 'p1', value: { id: 'p1', name: 'Linda B.', color: 'teal' } }] } as unknown as Event)
    expect(who()).toMatchObject({ name: 'Linda B.', color: 'teal' })
    assignCard('x', undefined)
    expect(who()).toBeUndefined()
    await settle()
    expect(sent[1]!.body).toEqual({ assignee: '' })
  })

  it('stay on the overview while that is loaded again', async () => {
    const other = { id: 'c', code: 'C', name: 'Other', color: 'plum', createdAt: '1' }, all = [{ ...view().board, code: 'B' }, other].map((b) => ({ ...b, role: 'admin', people: [], cardsPerList: [] }))
    const names = () => shownBoards.value!.map((b) => b.name)
    const told = (seq: number, type: string, board: object) => internals.apply({ seq, type, boardId: 'c', actor: { name: 'Owner', automated: false }, at: '', changes: [{ kind: 'board', id: 'c', value: board }] } as unknown as Event)
    replies = [{ body: all }, { seq: 5 }, { seq: 6 }]
    await loadBoards()
    updateBoard('c', { name: 'New' })
    await settle()
    told(5, 'board.updated', { ...other, name: 'New' })
    expect(names()).toEqual(['Board', 'New'])
    archiveBoard('c')
    expect(names()).toEqual(['Board'])
    await settle()
    told(6, 'board.archived', { ...other, name: 'New', archivedAt: '2' })
    expect(names()).toEqual(['Board'])
    told(7, 'board.restored', { ...other, name: 'New' })
    expect(names()).toEqual(['Board', 'New'])
  })

  it('keep what others changed on the same card meanwhile', async () => {
    replies = [{ seq: 9 }]
    renameCard('x', 'mine')
    internals.apply(event(6, card('x', 'l2', 'a5', 'theirs')))
    expect(shown()).toEqual({ l1: ['y'], l2: ['z', 'mine'] })
    await settle()
    internals.apply(event(9, card('x', 'l2', 'a5', 'mine')))
    expect(shown().l2).toEqual(['z', 'mine'])
  })

  it('are sent in order, one at a time', async () => {
    createCard('b', 'l1', 'first')
    createCard('b', 'l1', 'second')
    expect(shown().l1).toEqual(['x', 'y', 'first', 'second'])
    await settle()
    expect(sent.map((s) => (s.body as { title: string }).title)).toEqual(['first', 'second'])
  })

  it('are not made while the connection is gone', () => {
    online.value = false
    renameCard('x', 'new'); archiveCard('b', 'x')
    expect(shown().l1).toEqual(['x', 'y'])
    expect(sent).toEqual([])
    expect(shownToast.value?.text).toContain('offline')
  })

  it('can undo archiving, back to the same place', async () => {
    archiveCard('b', 'x')
    expect(shown().l1).toEqual(['y'])
    shownToast.value!.undo!()
    expect(shown().l1).toEqual(['x', 'y'])
    await settle()
    expect(sent.map((s) => s.path)).toEqual(['/cards/x/archive', '/cards/x/restore', '/cards/x/move'])
    expect(sent[2]!.body).toEqual({ listId: 'l1', first: true })
  })
})

describe('live events', () => {
  it('are ignored when the snapshot already has them', () => {
    internals.keepBoard(view(10))
    internals.apply(event(8, card('x', 'l1', 'a0', 'old')))
    expect(shown().l1).toEqual(['x', 'y'])
  })
  it('are replayed over a snapshot that is older', () => {
    internals.apply(event(8, card('x', 'l1', 'a0', 'newer')))
    internals.keepBoard(view(3))
    expect(shown().l1).toEqual(['newer', 'y'])
  })
  it('remove what was deleted', () => {
    internals.apply(event(8, undefined, 'x'))
    expect(shown().l1).toEqual(['y'])
  })
  it('reach an open card', () => {
    internals.keepCard({ seq: 1, card: card('x', 'l1', 'a0'), description: '', checklists: [], items: [], links: [], comments: [], history: [], attachments: [] } as unknown as Parameters<typeof internals.keepCard>[0])
    internals.apply({ ...event(2, card('x', 'l1', 'a0', 'renamed')), changes: [{ kind: 'card', id: 'x', value: card('x', 'l1', 'a0', 'renamed') }, { kind: 'description', id: 'x', value: { text: 'words' } }] } as unknown as Event)
    expect(shownCard('x').value).toMatchObject({ card: { title: 'renamed' }, description: 'words' })
    expect(problem.value).toBeNull()
  })
  it('add a comment after the older ones', () => {
    const said = (id: string, createdAt: string) => ({ id, cardId: 'x', text: id, author: { name: '', automated: false }, createdAt })
    internals.keepCard({ seq: 1, card: card('x', 'l1', 'a0'), description: '', checklists: [], items: [], links: [], comments: [said('second', '2026-01-02T00:00:00Z'), said('first', '2026-01-01T00:00:00Z')], history: [], attachments: [] } as unknown as Parameters<typeof internals.keepCard>[0])
    internals.apply({ ...event(2, card('x', 'l1', 'a0')), changes: [{ kind: 'comment', id: 'third', value: said('third', '2026-01-03T00:00:00Z') }] } as unknown as Event)
    expect(shownCard('x').value!.comments.map((c) => c.id)).toEqual(['first', 'second', 'third'])
  })
})

describe('who is writing', () => {
  const linda = { name: 'Linda', automated: false, personId: 'p2' }, codex = { name: 'Codex', automated: true, personId: 'p2', agentId: 'a1' }
  it('is there until their comment is', () => {
    signs.value = [{ cardId: 'x', who: linda, on: 'comment' }, { cardId: 'x', who: codex, on: 'thinking' }, { cardId: 'y', who: linda, on: 'comment' }]
    internals.apply({ ...event(2, card('x', 'l1', 'a0')), type: 'comment.created', actor: linda } as unknown as Event)
    expect(signs.value.map((s) => s.cardId + s.who.name)).toEqual(['xCodex', 'yLinda'])
    signs.value = []
  })
  it('is next to who works on the card, which stays', () => {
    const on = (who: typeof codex, on?: 'card' | 'thinking', ended?: boolean) => internals.signed({ cardId: 'x', who, ...(on && { on }), ...(ended && { ended }) })
    on(codex, 'card'); on(codex, 'thinking')
    expect(signs.value.map((s) => s.on)).toEqual(['card', 'thinking'])
    internals.apply({ ...event(3, card('x', 'l1', 'a0')), type: 'comment.created', actor: codex } as unknown as Event)
    expect(signs.value.map((s) => s.on)).toEqual(['card'])
    on(codex, 'thinking'); on(codex)
    expect([working('x', codex), working('y', codex), working('x', { ...codex, agentId: 'a2' }), working('x', linda)]).toEqual([true, false, false, false])
    on(codex, 'card', true)
    expect([signs.value, working('x', codex)]).toEqual([[], false])
  })
  it('is told once, and taken back only when nothing was sent', async () => {
    writing('x', 'comment'); writing('x', 'comment')
    wrote('x', 'description')
    wrote('x', 'comment')
    writing('x', 'comment')
    wrote('x', 'comment', true)
    await settle()
    expect(sent.map((s) => s.method + s.path)).toEqual(['POST/cards/x/working', 'DELETE/cards/x/working', 'POST/cards/x/working'])
  })
})

describe('places', () => {
  const at = [{ id: 'a', position: 'a0' }, { id: 'b', position: 'a1' }]
  it('are named by the neighbour before', () => {
    expect(spot(at, 0).body).toEqual({ first: true })
    expect(spot(at, 1).body).toEqual({ after: 'a' })
    expect(spot(at, 2).body).toEqual({})
    expect(spot(at, -1).body).toEqual({})
    const p = spot(at, 1).position
    expect(p > 'a0' && p < 'a1').toBe(true)
  })
  it('are between two others, or at an end, however close those are', () => {
    let some = ['a0', 'a1']
    for (let i = 0; i < 300; i++) { const at = i * 7919 % (some.length + 1); some.splice(at, 0, between(some[at - 1], some[at])) }
    expect(new Set(some).size).toBe(302)
    expect(some).toEqual([...some].sort())
    for (const [a, b] of [['a0', 'a0001'], ['Zz', 'a0'], ['a0V', 'a0V1'], [undefined, 'Zx']] as const) { const x = between(a, b); expect((a ?? '') < x && x < b).toBe(true) }
    expect(between('a0', 'a0')).toBe('a0')
  })
  it('get ids that sort by time', () => {
    expect(newId()).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/)
  })
})

describe('a move', () => {
  it('is told while the card is still in its old place, whoever makes it', async () => {
    const told: string[][] = [], tell = aboutToMove.tell
    aboutToMove.tell = (id, list) => { told.push([id, list, ...shown()[list]!]) }
    try {
      internals.apply({ ...event(5, card('x', 'l2', 'a1')), type: 'card.moved' } as Event)
      expect(told).toEqual([['x', 'l1', 'x', 'y']])
      expect(aboutToMove.listOf('x')).toBe('l2')
      replies = [{ status: 422, body: { detail: 'No.' } }]
      moveCard('b', 'y', 'l2', 0)
      expect(told[1]).toEqual(['y', 'l1', 'y'])
      await settle()
      expect(told[2]).toEqual(['y', 'l2', 'y', 'z', 'x']) // it goes back
      internals.apply(event(6, card('z', 'l2', 'a0', 'renamed')))
      expect(told.length).toBe(3)
    } finally { aboutToMove.tell = tell }
  })
})

describe('codes', () => {
  const coded = (code: string) => { const v = view(); return { ...v, board: { ...v.board, code }, cards: v.cards.map((c, i) => ({ ...c, code: `${code}-${i + 1}` })) } }

  it('lead to a board and its cards, in any case', () => {
    internals.keepBoard(coded('HOME'))
    expect([boardID('home'), cardID('Home-2'), cardID('HOME-9'), boardID('HOME-2'), cardID('HOME'), boardID('b'.repeat(36)), cardID('b'.repeat(36))]).toEqual(['b', 'y', undefined, undefined, undefined, undefined, undefined])
    expect([boardPath('b'), cardPath('y')]).toEqual(['/b/HOME', '/b/HOME-2'])
  })

  it('change on every card with the board, and the old ones still lead there', () => {
    internals.keepBoard(coded('HOME'))
    const board = { ...view().board, code: 'FLAT' }
    internals.apply({ ...event(2, undefined, 'b'), type: 'board.updated', cardId: undefined, changes: [{ kind: 'board', id: 'b', value: board }] } as unknown as Event)
    expect([...shownBoard('b').value!.cards.values()].flat().map((c) => c.code)).toEqual(['FLAT-1', 'FLAT-2', 'FLAT-3'])
    expect([boardID('HOME'), cardID('HOME-2'), cardID('FLAT-2')]).toEqual(['b', 'y', 'y'])
  })

  it('come with the answer for a new card', async () => {
    internals.keepBoard(coded('HOME'))
    createCard('b', 'l1', 'new')
    const made = shownBoard('b').value!.cards.get('l1')!.at(-1)!
    expect([made.code, cardPath(made.id)]).toEqual(['', '/b/' + made.id])
    internals.apply(event(3, { ...made, code: 'HOME-4' }))
    expect(cardPath(made.id)).toBe('/b/HOME-4')
    await settle()
  })
})

describe('somebody else', () => {
  const me = { id: 'me', name: 'Linda', color: 'blue' }, them = { id: 'them', name: 'Sam', color: 'rose' }
  const about = (seq: number, type: string, changes: object[], more = {}) => internals.apply({ seq, type, boardId: 'b', actor: { name: 'Sam', personId: 'them', automated: false }, at: '', changes, ...more } as unknown as Event)
  beforeEach(() => {
    session.value = { state: 'open', person: me } as typeof session.value
    internals.keepBoard({ ...view(), role: 'write', people: [{ ...me, role: 'write' }, { ...them, role: 'admin' }] } as Parameters<typeof internals.keepBoard>[0])
  })

  it('changes what the person may do on a board', () => {
    about(5, 'board.shared', [{ kind: 'member', id: 'me', value: { ...me, role: 'read' } }])
    const b = shownBoard('b').value!
    expect(b.role).toBe('read')
    expect(b.people).toHaveLength(2)
  })

  it('joins and leaves a board', () => {
    about(5, 'board.shared', [{ kind: 'member', id: 'k', value: { id: 'k', name: 'Kim', color: 'teal', role: 'read' } }])
    expect(shownBoard('b').value!.people!.map((p) => p.name)).toContain('Kim')
    about(6, 'board.shared', [{ kind: 'member', id: 'k' }])
    expect(shownBoard('b').value!.people!.map((p) => p.name)).not.toContain('Kim')
  })

  it('takes a board away', () => {
    about(5, 'board.removed', [])
    expect(shownBoard('b').value).toBeFalsy()
  })

  it('has a new name everywhere', () => {
    about(5, 'person.changed', [{ kind: 'person', id: 'them', value: { ...them, name: 'Samuel' } }], { boardId: undefined })
    expect(shownBoard('b').value!.people!.map((p) => p.name)).toContain('Samuel')
  })
})

describe('a list that shows only its last cards', () => {
  const day = 864e5, ago = (id: string, position: string, days: number) => ({ ...card(id, 'l1', position), inListSince: new Date(Date.now() - days * day).toISOString() })
  const all = [ago('new', 'a0', 1), ago('old', 'a1', 9), ago('mid', 'a2', 3), ago('oldest', 'a3', 20)]
  const list = (showLast: number, showDays = false) => ({ ...view().lists[0], showLast, showDays }) as List
  const ids = (cards: Card[] | undefined) => cards?.map((c) => c.id)
  const start = (showLast: number) => { internals.reset(); opened.value = []; internals.keepBoard({ ...view(), lists: [list(showLast), view().lists[1]], cards: [...all, card('z', 'l2', 'a0')] } as never) }

  it('goes by when they came in, and keeps their order', () => {
    expect(ids(lastCards(list(0), all))).toEqual(['new', 'old', 'mid', 'oldest'])
    expect(ids(lastCards(list(2), all))).toEqual(['new', 'mid'])
    expect(ids(lastCards(list(9), all))).toEqual(['new', 'old', 'mid', 'oldest'])
    expect(ids(lastCards(list(4, true), all))).toEqual(['new', 'mid'])
    expect(ids(lastCards(list(1, true), all))).toEqual([])
  })

  it('still has the older ones, and shows them when asked', () => {
    start(2)
    const b = () => shownBoard('b').value!
    expect(ids(b().cards.get('l1'))).toHaveLength(4)
    expect(ids(b().seen.get('l1'))).toEqual(['new', 'mid'])
    expect(b().counts.get('l1')).toMatchObject({ all: 4, older: 2, away: 0 })
    opened.value = ['l1']
    expect(ids(b().seen.get('l1'))).toEqual(['new', 'old', 'mid', 'oldest'])
    expect(b().counts.get('l1')).toMatchObject({ all: 4, older: 2, away: 0 })
  })

  it('takes a card where it was dropped among those that show', async () => {
    start(2)
    moveCard('b', 'z', 'l1', 1)
    expect(ids(shownBoard('b').value!.cards.get('l1'))).toEqual(['new', 'old', 'z', 'mid', 'oldest'])
    expect(ids(shownBoard('b').value!.seen.get('l1'))).toEqual(['new', 'z'])
    await settle()
    expect(sent[0]!.body).toEqual({ listId: 'l1', after: 'old' })
    start(2)
    moveCard('b', 'mid', 'l1', 0)
    expect(ids(shownBoard('b').value!.seen.get('l1'))).toEqual(['mid', 'new'])
  })
})

describe('a card that goes to another board', () => {
  const was = { ...card('x', 'l1', 'a0'), code: 'HOME-1' } as Card
  const came = { ...was, boardId: 'c', listId: 'm1', code: 'WORK-7' } as Card
  const to = (seq: number) => ({ ...event(seq, came), type: 'card.moved', boardId: 'c', listId: 'm1', from: { id: 'l1', name: 'One' } }) as Event
  const left = (seq: number) => ({ ...event(seq, undefined, 'x'), type: 'card.moved', from: { id: 'l1', name: 'One' } }) as Event
  beforeEach(() => internals.keepCard({ seq: 1, card: was, description: '', checklists: [], items: [], links: [], comments: [], history: [], attachments: [] } as unknown as Parameters<typeof internals.keepCard>[0]))

  it('stays open for whoever is on both, and its old address leads there', () => {
    internals.apply(to(2))
    internals.apply(left(3))
    expect(shown().l1).toEqual(['y'])
    expect(shownCard('x').value!.card.boardId).toBe('c')
    expect([cardID('HOME-1'), cardPath('x')]).toEqual(['x', '/b/WORK-7'])
  })

  it('is gone for whoever is only on the board it left', () => {
    internals.apply(left(3))
    expect(shown().l1).toEqual(['y'])
    expect(shownCard('x').value).toBeFalsy()
  })
})

describe('older cards that are not here', () => {
  const at = (id: string, day: number, list = 'l1', more = {}) => ({ ...card(id, list, 'a' + day), inListSince: `2026-12-0${day}T00:00:00Z`, ...more }) as Card
  const counts = () => shownBoard('b').value!.counts.get('l1')
  const ids = () => shownBoard('b').value!.seen.get('l1')!.map((c) => c.id)
  const tell = (seq: number, type: string, c: Card | undefined, more = {}) => internals.apply({ ...event(seq, c, c?.id ?? 'gone'), type, ...more } as Event)
  const page = (seq: number, cards: Card[], older?: object) => replies.push({ body: { seq, cards, older } })
  beforeEach(() => {
    opened.value = []
    const v = view()
    internals.keepBoard({ ...v, lists: [{ ...v.lists[0]!, showLast: 2, showDays: false }, v.lists[1]!], cards: [at('e', 5), at('d', 4), card('z', 'l2', 'a0')], older: [{ listId: 'l1', count: 3, from: 'c' }] })
  })

  it('are counted, and come when asked for, page by page', async () => {
    expect(counts()).toMatchObject({ all: 5, older: 3, away: 3 })
    page(1, [at('c', 3), at('b', 2)], { listId: 'l1', count: 1, from: 'a' })
    await Promise.all([loadOlder('b', 'l1'), loadOlder('b', 'l1')])
    expect(sent.map((s) => s.path)).toEqual(['/lists/l1/cards?from=c'])
    expect(counts()).toMatchObject({ all: 5, older: 3, away: 1 })
    expect(ids()).toEqual(['d', 'e'])
    opened.value = ['l1']
    expect(ids()).toEqual(['b', 'c', 'd', 'e'])
    page(1, [at('a', 1)])
    await loadOlder('b', 'l1')
    expect(counts()).toMatchObject({ all: 5, older: 3, away: 0 })
    await loadOlder('b', 'l1')
    expect(sent).toHaveLength(2)
  })

  it('stay right while others change, move, archive, and restore them', () => {
    tell(2, 'card.updated', at('c', 3, 'l1', { title: 'New' }))
    expect(counts()).toMatchObject({ all: 5, older: 3, away: 3 })
    tell(3, 'card.moved', at('c', 3)) // a new place in the same list
    expect(counts()!.away).toBe(3)
    tell(4, 'card.moved', at('c', 6, 'l2'), { from: { id: 'l1', name: 'One' } })
    expect(counts()).toMatchObject({ all: 4, older: 2, away: 2 })
    expect(shown().l2).toEqual(['z', 'c'])
    tell(5, 'card.moved', at('c', 7), { from: { id: 'l2', name: 'Two' } })
    expect(counts()).toMatchObject({ all: 5, older: 3, away: 2 })
    expect(ids()).toEqual(['e', 'c'])
    tell(6, 'card.archived', at('b', 2, 'l1', { archivedAt: 'x' }))
    expect(counts()).toMatchObject({ all: 4, older: 2, away: 1 })
    tell(7, 'member.removed', at('b', 2, 'l1', { archivedAt: 'x' }))
    expect(counts()!.away).toBe(1)
    tell(8, 'card.restored', at('b', 8))
    expect(ids()).toEqual(['c', 'b'])
    tell(9, 'card.created', at('n', 9))
    expect(counts()).toMatchObject({ all: 6, older: 4, away: 1 })
  })

  it('are one less when one goes to another board', () => {
    tell(2, 'card.moved', undefined, { listId: undefined, from: { id: 'l1', name: 'One' } })
    expect(counts()).toMatchObject({ all: 4, older: 2, away: 2 })
    expect(ids()).toEqual(['d', 'e'])
  })

  it('come as they are now, also when they changed while they were on their way', async () => {
    page(1, [at('c', 3), at('b', 2), at('a', 1)])
    const done = loadOlder('b', 'l1')
    tell(2, 'card.updated', at('c', 3, 'l1', { title: 'New' }))
    tell(3, 'card.archived', at('b', 2, 'l1', { archivedAt: 'x' }))
    tell(4, 'card.deleted', undefined, { changes: [{ kind: 'card', id: 'b' }] })
    tell(5, 'card.moved', at('a', 6, 'l2'), { from: { id: 'l1', name: 'One' } })
    await done
    opened.value = ['l1']
    expect(shown()).toEqual({ l1: ['New', 'd', 'e'], l2: ['z', 'a'] })
    expect(counts()).toMatchObject({ all: 3, older: 1, away: 0 })
  })

  it('come back with their list, and the board loads again when it shows other ones', async () => {
    const list = { ...view().lists[0]!, showLast: 2, showDays: false }
    const about = (seq: number, type: string, l: object, cards: Card[] = []) => internals.apply({ ...event(seq, undefined, 'l1'), type, cardId: undefined, changes: [{ kind: 'list', id: 'l1', value: l }, ...cards.map((c) => ({ kind: 'card', id: c.id, value: c }))] } as unknown as Event)
    about(2, 'list.updated', { ...list, name: 'Other' })
    await settle()
    expect(sent).toEqual([])
    replies = [{ body: { ...view(3), cards: [at('e', 5)], older: undefined } }]
    about(3, 'list.updated', { ...list, showLast: 9 })
    await settle()
    expect(sent.map((s) => s.path)).toEqual(['/boards/b?recent=true'])
    expect(counts()).toMatchObject({ all: 1, older: 0, away: 0 })
    internals.keepBoard({ ...view(3), older: [{ listId: 'l1', count: 3, from: 'c' }] })
    about(4, 'list.archived', { ...list, archivedAt: 'x' })
    about(5, 'list.restored', list, [at('a', 1), at('b', 2), at('c', 3), card('x', 'l1', 'a0'), card('y', 'l1', 'a1')])
    expect(counts()).toMatchObject({ all: 5, away: 0 })
  })

  it('say when they can’t be loaded, and are still there to try again', async () => {
    replies = [{ status: 500 }]
    await loadOlder('b', 'l1')
    expect(shownToast.value?.text).toContain('Try again')
    expect(counts()!.away).toBe(3)
  })
})

describe('loading', () => {
  it('says that something isn’t there only when the server does', async () => {
    replies = [{ status: 404, body: { detail: 'Not found.' } }]
    expect(await until(() => loadBoard('gone'))).toBe(false)
    let ended = false
    vi.stubGlobal('window', { setTimeout: () => 1 })
    replies = ['unreachable']
    until(() => loadBoard('later')).then(() => { ended = true })
    await settle()
    expect(ended).toBe(false)
  })
})

it('counts older cards once, whatever happens on them', () => {
  internals.keepBoard({ ...view(), older: [{ listId: 'l1', count: 7, from: '' }] } as never)
  const all = () => shownBoard('b').value!.counts.get('l1')!.all, away = card('old', 'l1', 'Zz')
  expect(all()).toBe(9)
  internals.apply({ ...event(2, away), type: 'comment.created' })
  internals.apply({ ...event(3, away), type: 'checklist.created' })
  expect(all()).toBe(9)
  internals.apply({ ...event(4, card('new', 'l1', 'a5')), type: 'card.created' })
  expect(all()).toBe(10)
})

describe('what is assigned to the person', () => {
  const me = { automated: false, name: 'Sam', personId: 'me' }
  const mine = (id: string, more = {}) => ({ ...card(id, 'l1', 'a0'), assignee: me, listName: 'One', listColor: 'none', boardName: 'Board', ...more })
  const answer = (seq: number, ...cards: object[]) => ({ body: { seq, cards, done: [] } })
  const titles = () => shownMine.value!.cards.map((c) => c.title)
  beforeEach(async () => {
    session.value = { state: 'open', person: { id: 'me', name: 'Sam' } } as typeof session.value
    replies = [answer(1, mine('x'), mine('y'))]
    await loadMine()
    sent = []
  })
  const later = () => new Promise((r) => setTimeout(r, 230))

  it('changes at once, and is asked for again when something about it changed', async () => {
    expect(titles()).toEqual(['x', 'y'])
    replies = [answer(3, mine('y', { title: 'y2', lastComment: { text: 'New' } }))]
    internals.apply(event(2, { ...card('x', 'l1', 'a0'), archivedAt: 'now' }))
    internals.apply(event(3, { ...mine('y'), title: 'y2' } as Card))
    expect(titles()).toEqual(['y2'])
    await later()
    expect(sent.map((s) => s.path)).toEqual(['/cards/assigned']) // once for both
    expect(shownMine.value!.cards[0]!.lastComment!.text).toBe('New')
  })

  it('leaves the server alone when it is about something else', async () => {
    internals.apply(event(2, card('z', 'l2', 'a0', 'z2')))
    await later()
    expect(sent).toEqual([])
  })

  it('hears of a card that is new to the person, and of a list that means done now', async () => {
    replies = [answer(2, mine('z')), answer(3)]
    internals.apply(event(2, mine('z') as Card))
    await later()
    expect(titles()).toEqual(['z'])
    internals.apply({ seq: 3, type: 'list.updated', boardId: 'b', actor: me, at: '', changes: [{ kind: 'list', id: 'l1', value: { id: 'l1', done: true } }] } as unknown as Event)
    await later()
    expect(titles()).toEqual([])
  })

  it('shows what the person changes before it is saved', async () => {
    replies = [{ seq: 9 }]
    archiveCard('b', 'x')
    expect(titles()).toEqual(['y'])
    await settle()
  })
})

describe('a board that is filtered', () => {
  const ids = (list = 'l1') => shownBoard('b').value!.seen.get(list)!.map((c) => c.id), by = (...all: string[]) => { own.value = all }
  const has = (id: string, position: string, ...labels: string[]) => ({ ...card(id, 'l1', position), labels })
  beforeEach(() => {
    internals.keepBoard({ ...view(), board: { ...view().board, code: 'HOME' }, lists: [{ ...view().lists[0], showLast: 2 }, view().lists[1]], cards: [has('a', 'a0', 'bug'), has('b', 'a1'), has('c', 'a2', 'bug'), has('d', 'a3'), has('e', 'a4', 'bug:frontend')] } as never)
    path.value = '/b/HOME'
    by('label=bug'); staying.value = []
    return () => { by(); staying.value = []; path.value = '/' }
  })

  it('has the older cards that fit too, and nothing on another board', () => {
    expect(ids()).toEqual(['a', 'c', 'e'])
    expect(shownBoard('b').value!.cards.get('l1')).toHaveLength(5)
    path.value = '/'
    expect(ids()).toHaveLength(2)
  })
  it('puts a card right after the one above it', async () => {
    moveCard('b', 'a', 'l1', 1)
    expect(shownBoard('b').value!.cards.get('l1')!.map((c) => c.id)).toEqual(['b', 'c', 'a', 'd', 'e'])
    moveCard('b', 'e', 'l1', 0)
    expect(shownBoard('b').value!.cards.get('l1')!.map((c) => c.id)).toEqual(['e', 'b', 'c', 'a', 'd'])
    await settle()
    expect(sent.map((s) => s.body)).toEqual([{ listId: 'l1', after: 'c' }, { listId: 'l1', first: true }])
  })
  it('gives a new card what it asks for, and shows it until the filter changes', async () => {
    by('label=bug', 'due=late')
    createCard('b', 'l1', 'New')
    expect(ids()).toHaveLength(1)
    staying.value = []
    expect(ids()).toEqual([])
    await settle()
    expect(sent[0]!.body).toMatchObject({ title: 'New', labels: ['bug'] })
  })
  it('takes You for whoever is looking, also for a new card', async () => {
    const was = session.value, look = (id: string) => { session.value = { ...was, state: 'open', person: { id, name: id } } as typeof session.value }
    internals.keepBoard({ ...view(), board: { ...view().board, code: 'HOME' }, people: [{ id: 'sam', name: 'Sam', role: 'admin', color: 'teal' }], cards: [{ ...card('a', 'l1', 'a0'), assignee: { automated: false, name: 'Sam', personId: 'sam' } }, card('b', 'l1', 'a1')] } as never)
    by('person=me')
    look('linda')
    expect(ids()).toEqual([])
    look('sam')
    expect(ids()).toEqual(['a'])
    createCard('b', 'l1', 'Mine')
    await settle()
    expect(sent[0]!.body).toMatchObject({ title: 'Mine', assignee: 'sam' })
    session.value = was
  })
})

describe('a view', () => {
  const beta = { id: 'v1', name: 'Beta', slug: 'beta', labels: ['beta'], allLabels: false, people: [], due: [] }
  const ids = () => shownBoard('b').value!.seen.get('l1')!.map((c) => c.id)
  const base = (...views: object[]) => ({ ...view().board, code: 'HOME', views })
  const tell = (seq: number, board: object, ...more: object[]) => internals.apply({ seq, type: 'board.updated', boardId: 'b', actor: { name: 'Linda', automated: false }, at: '', changes: [{ kind: 'board', id: 'b', value: board }, ...more] } as unknown as Event)
  beforeEach(() => {
    vi.stubGlobal('history', { pushState: () => {}, replaceState: () => {} })
    internals.keepBoard({ ...view(), board: base(beta), cards: [{ ...card('a', 'l1', 'a0'), labels: ['beta'] }, { ...card('b', 'l1', 'a1'), code: 'HOME-2', labels: ['bug'] }, card('c', 'l1', 'a2')] } as never)
    path.value = '/b/HOME'
    go('/b/HOME/beta')
    return () => { own.value = inView.value = undefined; path.value = '/' }
  })

  it('shows its cards, and the whole board again after it', () => {
    expect(openView.value?.name).toBe('Beta')
    expect(ids()).toEqual(['a'])
    expect(openPath('b')).toBe('/b/HOME/beta')
    go('/b/HOME')
    expect(ids()).toEqual(['a', 'b', 'c'])
  })
  it('knows which labels all its cards have', () => {
    expect(shared.value).toEqual(['beta'])
    own.value = ['label=beta', 'label=bug']
    expect(shared.value).toEqual([])
    own.value = ['label=beta', 'label=bug', 'labels=all']
    expect(shared.value).toEqual(['beta', 'bug'])
    own.value = ['person=me']
    expect(shared.value).toEqual([])
    go('/b/HOME')
    own.value = ['label=beta']
    expect(shared.value).toEqual([])
  })
  it('stays open behind a card', () => {
    go('/b/HOME-2')
    expect(openView.value?.id).toBe('v1')
    expect(ids()).toContain('a')
    go(openPath('b'))
    expect(openView.value?.id).toBe('v1')
  })
  it('follows what somebody else saves, but not over a change made here', () => {
    tell(5, base({ ...beta, name: 'Bugs', slug: 'bugs', labels: ['bug'] }))
    expect(openPath('b')).toBe('/b/HOME/bugs')
    expect(ids()).toEqual(['b'])
    own.value = ['label=beta', 'label=bug']
    tell(6, base({ ...beta, labels: ['beta'] }))
    expect(ids()).toEqual(['a', 'b'])
  })
  it('leaves its filter when somebody else deletes it', () => {
    tell(5, base())
    expect(inView.value).toBeUndefined()
    expect(filter.value).toEqual(['label=beta'])
    expect(shownToast.value?.text).toMatch(/deleted/)
  })
  it('is saved with what was changed, and keeps the change when that fails', async () => {
    own.value = ['label=beta', 'label=bug']
    expect(changes.value).toBeTruthy()
    replies = [{ status: 500 }, { seq: 9 }]
    saveView()
    expect(changes.value).toBeUndefined()
    await settle()
    expect(changes.value).toEqual(['label=beta', 'label=bug'])
    saveView()
    await settle()
    expect(changes.value).toBeUndefined()
    expect(own.value).toBeUndefined()
    expect(sent[1]).toEqual({ method: 'PATCH', path: '/boards/b/views/v1', body: { labels: ['beta', 'bug'], allLabels: false, people: [], due: [], text: '' } })
  })
  it('is made from the filter, and opens', async () => {
    go('/b/HOME')
    own.value = ['label=bug', 'person=me']
    replies = [{ seq: 9 }]
    createView('Mine')
    expect(openView.value).toMatchObject({ name: 'Mine', people: ['me'] })
    expect(changes.value).toBeUndefined()
    await settle()
    expect(sent[0]).toMatchObject({ method: 'POST', path: '/boards/b/views', body: { name: 'Mine', labels: ['bug'] } })
    expect(taken('b', ' mine ')).toBe('This board already has a view “Mine”.')
    expect(taken('b', 'Beta', 'v1')).toBe('')
  })
  it('that can’t be made leaves the filter', async () => {
    go('/b/HOME')
    own.value = ['label=bug']
    replies = [{ status: 409, body: { error: 'Taken' } }]
    createView('Mine')
    await settle()
    expect(openView.value).toBeUndefined()
    expect(filter.value).toEqual(['label=bug'])
    expect(shownToast.value?.kind).toBe('problem')
  })
  it('leads to the whole board when it is deleted here', async () => {
    replies = [{ seq: 9 }]
    deleteView('b', beta as never)
    expect(filter.value).toEqual([])
    expect(shownToast.value).toBeNull()
    await settle()
    expect(sent[0]).toMatchObject({ method: 'DELETE', path: '/boards/b/views/v1' })
  })
  it('has the new name of a label', () => {
    own.value = ['label=beta', 'label=bug']
    tell(5, base({ ...beta, labels: ['stage'] }), { kind: 'label', id: 'b', value: { name: 'beta', newName: 'stage' } })
    expect(filter.value).toEqual(['label=stage', 'label=bug'])
    expect(ids()).toEqual(['a', 'b'])
  })
  it('goes where it is dropped', async () => {
    internals.keepBoard({ ...view(), board: base(beta, { ...beta, id: 'v2', name: 'Mine' }) } as never)
    arrange.view!('b', 'v2', 0)
    expect(shownBoard('b').value!.board.views.map((v) => v.id)).toEqual(['v2', 'v1'])
    await settle()
    expect(sent[0]).toMatchObject({ method: 'PATCH', path: '/boards/b/views/v2', body: { first: true } })
  })
})
