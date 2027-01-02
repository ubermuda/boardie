// Compares every answer, the live stream, and database rows with recorded Go answers.
//   node check.mjs zig
// Recording is explicit and only used by scripts/record-zig-answers.mjs.
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { readFileSync, writeFileSync } from 'node:fs'
import { fixturePath, packFixture, readFixture, seedTimeNormalizer } from './fixture.mjs'
import { createServer } from 'node:http'
import { DatabaseSync } from 'node:sqlite'
import { setTimeout as sleep } from 'node:timers/promises'
import { unzip } from '../../scripts/unzip.mjs'
import { follow, known, out, start } from './lib.mjs'

const recording = process.argv[2] === '--record', other = recording ? 'go' : (process.argv[2] ?? 'zig')
const fixture = recording ? undefined : readFixture()
const expected = fixture?.expected
const k = known(), began = new Date().toISOString(), seedTime = seedTimeNormalizer(k)
const B = k.boards[50], big = k.boards[1000]
const id = (n) => `0190a000-0000-7000-8000-${String(n).padStart(12, '0')}`
const long = 'Naïve “quotes” <b>&amp;</b> 日本語 🐦 \\ / \u2028 tab\tend'

// Stands in for Gravatar. What it answers depends on the address.
const picture = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==', 'base64')
const hash = (email) => createHash('sha256').update(email).digest('hex')
const faces = {
  [hash('sam@example.com')]: (r) => r.end(picture), [hash('moved@example.com')]: (r) => r.writeHead(302, { Location: `/avatar/${hash('sam@example.com')}?s=512` }).end(),
  [hash('away@example.com')]: (r) => r.writeHead(302, { Location: 'http://127.0.0.2:1/x' }).end(), [hash('round@example.com')]: (r) => r.writeHead(302, { Location: `/avatar/${hash('round@example.com')}` }).end(),
  [hash('ill@example.com')]: (r) => r.writeHead(500).end(), [hash('text@example.com')]: (r) => r.end('Not a picture'), [hash('large@example.com')]: (r) => r.end(Buffer.alloc((5 << 20) + 1)),
}
const gravatar = createServer((q, r) => (faces[q.url.slice(8, 72)] ?? ((x) => x.writeHead(404).end()))(r)).listen(0, '127.0.0.1')
await new Promise((ok) => gravatar.on('listening', ok))
const person = { Cookie: k.cookie, Authorization: '' }

const calls = [
  ['GET', '/api/v1/session'], ['GET', '/api/v1/boards'],
  ['GET', '/api/v1/boards/' + B.id], ['GET', '/api/v1/boards/' + B.id.toUpperCase()], ['GET', '/api/v1/boards/' + B.code.toLowerCase()],
  ['GET', `/api/v1/boards/${B.id}?include=descriptions,comments`], ['GET', `/api/v1/boards/${big.code}?list=doing&list=Done&include=comments,descriptions`],
  ['GET', `/api/v1/boards/${big.code}?list=nothing`], ['GET', `/api/v1/boards/${big.code}?list=${id(1)}`],
  ['GET', '/api/v1/boards/NOPE'], ['GET', '/api/v1/boards/' + id(9)], ['GET', '/api/v1/boards/no-pe!'],
  ['GET', '/api/v1/cards/' + k.full], ['GET', '/api/v1/cards/' + big.codes[7].toLowerCase()], ['GET', '/api/v1/cards/' + id(9)], ['GET', '/api/v1/cards/BO5-9999'], ['GET', '/api/v1/cards/x'],
  // The order of the boards
  ['POST', `/api/v1/boards/${big.id}/move`, { first: true }], ['GET', '/api/v1/boards'], ['POST', `/api/v1/boards/${B.code.toLowerCase()}/move`, { after: big.id.toUpperCase() }], ['POST', `/api/v1/boards/${B.id}/move`, { after: big.id }], ['POST', `/api/v1/boards/${big.id}/move`, {}], ['GET', '/api/v1/boards'],
  ['POST', `/api/v1/boards/${B.id}/move`, { after: B.id }], ['POST', `/api/v1/boards/${B.id}/move`, { after: id(9) }], ['POST', `/api/v1/boards/${B.id}/move`, { after: big.id, first: true }], ['POST', `/api/v1/boards/${id(9)}/move`, { first: true }], ['POST', '/api/v1/boards/NOPE/move', {}], ['POST', `/api/v1/boards/${B.id}/move`, { after: 'x' }], ['POST', `/api/v1/boards/${B.id}/move`],
  // Lists
  ['POST', `/api/v1/boards/${B.id}/lists`, { id: id(100), name: '  New   list ', color: 'sky', cardLimit: 3, after: B.lists[1] }],
  ['POST', `/api/v1/boards/${B.id}/lists`, { id: id(100), name: 'Again' }], ['POST', `/api/v1/boards/${B.id}/lists`, { id: id(101), name: ' ' }],
  ['POST', `/api/v1/boards/${B.id}/lists`, { id: id(102), name: 'First', first: true }], ['POST', `/api/v1/boards/${B.id}/lists`, { name: 'Both', first: true, after: B.lists[0] }],
  ['POST', `/api/v1/boards/${B.id}/lists`, { name: 'Pink', color: 'pink' }], ['POST', `/api/v1/boards/${B.id}/lists`, { name: 7 }], ['POST', `/api/v1/boards/${B.id}/lists`, { name: 'a', other: 1 }], ['POST', `/api/v1/boards/${B.id}/lists`, '{"name":'],
  ['PATCH', '/api/v1/lists/' + id(100), { name: 'Renamed', color: 'rose', cardLimit: 0, collapsed: true }], ['PATCH', '/api/v1/lists/' + id(100), { name: 'Renamed' }], ['PATCH', '/api/v1/lists/' + id(9), { name: 'x' }], ['PATCH', '/api/v1/lists/' + id(100), { cardLimit: 10000 }],
  ['POST', `/api/v1/lists/${id(100)}/move`, {}], ['POST', `/api/v1/lists/${id(100)}/move`, { first: true }], ['POST', `/api/v1/lists/${id(100)}/move`, { after: B.lists[2].toUpperCase() }], ['POST', `/api/v1/lists/${id(100)}/move`, { after: id(100) }], ['POST', `/api/v1/lists/${id(100)}/move`, { after: id(9) }],
  // Cards
  ['POST', `/api/v1/lists/${id(100)}/cards`, { id: id(200), title: long, description: long + '\n\n' + long }], ['POST', `/api/v1/lists/${id(100)}/cards`, { id: id(200), title: 'Same' }],
  ['POST', `/api/v1/lists/${id(100)}/cards`, { id: id(201), title: 'First', first: true }], ['POST', `/api/v1/lists/${id(100)}/cards`, { id: id(202), title: 'After', after: id(201) }],
  ['POST', `/api/v1/lists/${id(100)}/cards`, { id: id(203), title: 'Not there', after: B.cards[0] }], ['POST', `/api/v1/lists/${id(100)}/cards`, { title: '' }], ['POST', `/api/v1/lists/${id(100)}/cards`, { title: 'x'.repeat(501) }], ['POST', `/api/v1/lists/${id(100)}/cards`, { title: 'é'.repeat(500), id: id(204) }], ['POST', `/api/v1/lists/${id(100)}/cards`, {}], ['POST', `/api/v1/lists/${id(9)}/cards`, { title: 'x' }],
  ...Array.from({ length: 12 }, (_, i) => ['POST', `/api/v1/lists/${id(100)}/cards`, { id: id(300 + i), title: `Between ${i}`, after: id(201) }]),
  ['PATCH', '/api/v1/cards/' + id(200), { title: 'New title', description: '# Head\n\n- [ ] one **bold** _it_\n- two [link](https://x.y "t")' }], ['PATCH', '/api/v1/cards/' + id(200), { title: 'New title' }], ['PATCH', '/api/v1/cards/' + id(200), {}],
  ['PATCH', '/api/v1/cards/' + id(200), { replace: [{ old: 'two', new: 'three' }, { old: 'one', new: '1' }] }], ['PATCH', '/api/v1/cards/' + id(200), { replace: [{ old: 'gone', new: '' }] }], ['PATCH', '/api/v1/cards/' + id(200), { replace: [{ old: 'b', new: '' }] }], ['PATCH', '/api/v1/cards/' + id(200), { description: 'x', replace: [{ old: 'b', new: '' }] }],
  ['PATCH', '/api/v1/cards/' + id(200), { description: '' }], ['PATCH', '/api/v1/cards/' + id(200), { description: 'A line\nand a second one that is quite a lot longer than forty characters, to change near its end' }], ['PATCH', '/api/v1/cards/' + id(200), { description: 'A line\nand a second one that is quite a lot longer than forty characters, to change close to its end' }],
  ['POST', `/api/v1/cards/${id(200)}/move`, { listId: B.lists[0] }], ['POST', `/api/v1/cards/${id(200)}/move`, { listId: 'renamed', first: true }], ['POST', `/api/v1/cards/${id(200)}/move`, { listId: id(100), after: id(201) }], ['POST', `/api/v1/cards/${id(200)}/move`, { listId: id(100), after: id(200) }], ['POST', `/api/v1/cards/${id(200)}/move`, { listId: 'none' }], ['POST', `/api/v1/cards/${id(200)}/move`, { listId: big.lists[0] }], ['POST', `/api/v1/cards/${id(200)}/move`, {}], ['POST', `/api/v1/cards/${id(200)}/move`, { listId: B.lists[0], after: B.codes[5].toLowerCase() }],
  ['GET', '/api/v1/cards/' + id(200)], ['GET', `/api/v1/cards/${id(200)}/history`],
  // Who has a card
  ...['me', ' ME ', '', '', 'sam', 'Nobody Here', id(9), 7].map((assignee) => ['PATCH', '/api/v1/cards/' + id(200), { assignee }]), ['PATCH', '/api/v1/cards/' + id(200), { title: 'Mine', assignee: 'me' }],
  ['POST', `/api/v1/lists/${id(100)}/cards`, { id: id(320), title: 'For Sam', assignee: 'Sam' }], ['POST', `/api/v1/lists/${id(100)}/cards`, { title: 'For nobody', assignee: 'x' }],
  ['PATCH', '/api/v1/cards', { cards: [{ cardId: B.codes[1], assignee: 'me', comment: 'On it' }, { cardId: B.cards[2], listId: 'Done', assignee: 'Sam' }] }], ['PATCH', '/api/v1/cards', { cards: [{ cardId: B.codes[1], assignee: '' }, { cardId: B.cards[2], assignee: 'x' }] }],
  ['GET', '/api/v1/cards/' + id(200)], ['GET', `/api/v1/cards/${id(200)}/history`], ['GET', '/api/v1/cards?text=mine'],
  // Lists that show only their last cards
  ['PATCH', '/api/v1/lists/' + big.lists[0], { showLast: 3 }], ['PATCH', '/api/v1/lists/' + big.lists[1], { showLast: 2, showDays: true }], ['PATCH', '/api/v1/lists/' + big.lists[1], { showLast: 2 }], ['PATCH', '/api/v1/lists/' + big.lists[2], { showLast: 10000 }],
  ['GET', `/api/v1/boards/${big.code}?recent=true`], ['GET', `/api/v1/boards/${big.code}?recent=true&include=descriptions,comments`], ['GET', `/api/v1/boards/${big.code}?recent=true&list=${big.lists[0]}`], ['GET', `/api/v1/boards/${big.code}?recent=perhaps`], ['GET', `/api/v1/boards/${big.code}?recent=false`],
  ['GET', `/api/v1/lists/${big.lists[0]}/cards`], ['GET', `/api/v1/lists/${big.lists[0]}/cards?from={from}`], ['GET', `/api/v1/lists/${big.lists[0]}/cards?from={from}`], ['GET', `/api/v1/lists/${big.lists[0]}/cards?from=x`], ['GET', `/api/v1/lists/${big.lists[0]}/cards?from=x_${id(1)}`], ['GET', `/api/v1/lists/${big.lists[0]}/cards?from=2026-01-01T00:00:00Z_x`], ['GET', `/api/v1/lists/${big.lists[0]}/cards?from=2020-01-01T02:00:00%2B02:00_${id(1)}`], ['GET', `/api/v1/lists/${id(9)}/cards`],
  ['POST', `/api/v1/cards/${big.cards[9]}/move`, { listId: big.lists[0] }], ['POST', `/api/v1/cards/${big.cards[9]}/move`, { listId: big.lists[0], first: true }], ['GET', `/api/v1/boards/${big.code}?recent=true`],
  ['POST', `/api/v1/boards/${B.id}/lists`, { id: id(110), name: 'Last ones', showLast: 5, showDays: true }], ['POST', `/api/v1/lists/${id(110)}/archive`], ['GET', `/api/v1/lists/${id(110)}/cards`],
  // Batches
  ['PATCH', '/api/v1/cards', { cards: [{ cardId: B.codes[1], title: 'Batch', comment: 'Said **this**' }, { cardId: B.cards[2], listId: 'Done', first: true }, { cardId: B.codes[1], comment: 'And that' }, { cardId: B.cards[3], first: true }] }],
  ['PATCH', '/api/v1/cards', { cards: [{ cardId: B.codes[4], title: 'Undone' }, { cardId: 'BO5-9999', title: 'x' }] }], ['PATCH', '/api/v1/cards', { cards: [{ cardId: B.codes[4] }] }], ['PATCH', '/api/v1/cards', { cards: [] }], ['GET', '/api/v1/cards/' + B.codes[4]],
  // Checklists
  ['POST', `/api/v1/cards/${id(200)}/checklists`, { id: id(400), name: 'Steps' }], ['POST', `/api/v1/cards/${id(200)}/checklists`, { id: id(401), name: 'More' }], ['PATCH', '/api/v1/checklists/' + id(400), { name: 'Stages' }], ['PATCH', '/api/v1/checklists/' + id(400), { name: 'Stages' }],
  ['POST', `/api/v1/checklists/${id(400)}/items`, { id: id(410), text: 'One' }], ['POST', `/api/v1/checklists/${id(400)}/items`, { id: id(411), text: 'Two' }], ['PATCH', '/api/v1/items/' + id(410), { done: true }], ['PATCH', '/api/v1/items/' + id(410), { done: false, text: 'Uno' }], ['PATCH', '/api/v1/items/' + id(411), { done: true, text: 'Dos' }], ['PATCH', '/api/v1/items/' + id(411), {}],
  ['DELETE', '/api/v1/items/' + id(410)], ['DELETE', '/api/v1/items/' + id(410)], ['DELETE', '/api/v1/checklists/' + id(401)],
  // Comments
  ['POST', `/api/v1/cards/${id(200)}/comments`, { id: id(500), text: ' Some `code`\n\n> quoted\n\n```\nfence\n```\n' + 'long text here '.repeat(20) }], ['PATCH', '/api/v1/comments/' + id(500), { text: 'Shorter' }], ['PATCH', '/api/v1/comments/' + id(500), { text: 'Shorter' }], ['POST', `/api/v1/cards/${id(200)}/comments`, { id: id(501), text: 'Second' }], ['DELETE', '/api/v1/comments/' + id(501)], ['POST', `/api/v1/cards/${id(200)}/comments`, { text: '  ' }],
  ['GET', '/api/v1/cards/' + id(200)],
  // Links. Nothing is asked for a title: BOARDIE_LINK_TITLES is off here.
  ...[{ id: id(700), url: 'https://github.com/ubermuda/boardie/pull/1' }, { id: id(701), url: ' https://example.com/a?b=c#d ', name: '  A   name ' }, { url: 'https://github.com/ubermuda/boardie/pull/1', name: 'Again' }, { id: id(700), url: 'https://example.com/other' }, { id: id(702), url: 'codex://threads/0190a000-0000-7000-8000-000000000001' }, { id: id(703), url: 'https://claude.ai/chat/x' }, { id: id(704), url: 'http://EXAMPLE.com:80/É ü' },
    { url: 'javascript:alert(1)' }, { url: 'ftp://example.com' }, { url: '' }, { url: 'https://' }, { url: 'https://example.com/' + 'x'.repeat(3000) }, { url: 'https://example.com/n', name: 'x'.repeat(600) }, {}].map((body) => ['POST', `/api/v1/cards/${id(200)}/links`, body]),
  ['POST', `/api/v1/cards/${B.codes[1]}/links`, { id: id(705), url: 'https://example.com' }], ['POST', `/api/v1/cards/${id(9)}/links`, { url: 'https://example.com' }], ['POST', `/api/v1/cards/${id(200)}/links/title`, { url: 'https://example.com/x' }], ['POST', `/api/v1/cards/${id(200)}/links/title`, { url: 'x' }],
  ['GET', '/api/v1/cards/' + id(200)], ['DELETE', '/api/v1/links/' + id(701)], ['DELETE', '/api/v1/links/' + id(701)], ['DELETE', '/api/v1/links/x'], ['GET', '/api/v1/cards/' + id(200)], ['GET', `/api/v1/cards/${id(200)}/history`],
  // What is assigned to you, and lists that mean done
  ...['', '?person=true', `?list=${B.lists[0]}`, `?person=true&list=${id(9)}`, '?list=x', '?person=maybe'].map((x) => ['GET', '/api/v1/cards/assigned' + x]),
  ['PATCH', '/api/v1/cards', { cards: [{ cardId: big.cards[5], assignee: 'Sam' }, { cardId: big.cards[6], assignee: 'Sam' }, { cardId: B.cards[2], assignee: 'Sam' }, { cardId: big.cards[7], assignee: 'me' }] }], ['POST', `/api/v1/cards/${big.cards[5]}/comments`, { text: 'For you, **Sam**\n\n- one' }],
  ['PATCH', '/api/v1/lists/' + B.lists[2], { done: true }], ['PATCH', '/api/v1/lists/' + B.lists[2], { done: true }], ['PATCH', '/api/v1/lists/' + big.lists[0], { done: true }], ['PATCH', '/api/v1/lists/' + big.lists[0], { done: 'yes' }], ['POST', `/api/v1/boards/${B.id}/lists`, { id: id(120), name: 'Finished', done: true }],
  ...['', '?person=true', `?person=true&list=${big.lists[0]}`, `?person=true&list=${B.lists[2]}`].map((x) => ['GET', '/api/v1/cards/assigned' + x]), ['GET', '/api/v1/cards/assigned', undefined, person], ['GET', '/for-you', undefined, person], ['GET', '/for-you', undefined, { Authorization: '' }], ['PATCH', '/api/v1/lists/' + big.lists[0], { done: false }], ['GET', '/api/v1/boards/' + B.id],
  // Finding, archive, activity
  ['GET', '/api/v1/cards?text=uno'], ['GET', '/api/v1/cards?text=dos+NEW'], ['GET', '/api/v1/cards?text=normal+card&board=' + big.code], ['GET', '/api/v1/cards?text=%C3%89'], ['GET', '/api/v1/cards?text='], ['GET', '/api/v1/cards'],
  ['POST', `/api/v1/cards/${id(202)}/archive`], ['POST', `/api/v1/cards/${id(202)}/archive`], ['PATCH', '/api/v1/cards/' + id(202), { title: 'x' }], ['POST', `/api/v1/cards/${id(202)}/restore`], ['POST', `/api/v1/cards/${id(202)}/restore`],
  ['POST', `/api/v1/cards/${id(201)}/archive`], ['POST', `/api/v1/lists/${id(100)}/archive`], ['PATCH', '/api/v1/lists/' + id(100), { name: 'x' }], ['POST', `/api/v1/cards/${id(201)}/restore`], ['GET', '/api/v1/boards/' + B.id], ['POST', `/api/v1/lists/${id(100)}/restore`], ['POST', `/api/v1/lists/${id(100)}/restore`],
  ['PATCH', '/api/v1/boards/' + B.id, { name: 'Another name', color: 'plum' }], ['PATCH', '/api/v1/boards/' + B.id, { code: 'fifty' }], ['PATCH', '/api/v1/boards/' + B.id, { code: big.code }], ['PATCH', '/api/v1/boards/' + B.id, { code: '1' }], ['GET', '/api/v1/boards/' + B.code], ['GET', '/api/v1/cards/' + B.codes[1]],
  ['GET', `/api/v1/boards/${B.id}/activity`], ['GET', `/api/v1/boards/${B.id}/activity?unseen=true`], ['GET', `/api/v1/boards/${B.id}/activity?after=6200&before=6260`], ['GET', `/api/v1/boards/${B.id}/activity?unseen=true&after=3`],
  ['POST', `/api/v1/boards/${B.id}/activity/seen`, { after: 0, through: 999999 }],
  ['POST', `/api/v1/boards/${B.id}/activity/seen`, { after: 0, through: 999999 }, { Cookie: k.cookie, Authorization: '' }], ['POST', `/api/v1/boards/${B.id}/activity/seen`, { after: 0, through: 999999 }, { Cookie: k.cookie, Authorization: '' }], ['GET', `/api/v1/boards/${B.id}/activity?unseen=true`],
  ['PATCH', '/api/v1/cards/' + id(200), { title: 'By the person' }, { Cookie: k.cookie, Authorization: '', 'Boardie-Client': 'me' }],
  // Who may do what
  ['GET', '/api/v1/boards', undefined, { Authorization: 'Bearer nonsense' }], ['GET', '/api/v1/boards', undefined, { Authorization: '' }], ['GET', '/api/v1/boards', undefined, { Authorization: '', Cookie: 'boardie=wrong' }], ['GET', '/api/v1/session', undefined, { Authorization: '', Cookie: k.cookie }], ['GET', '/api/v1/nothing'],
  // Several people. {person} is whoever was invited last, and {code} is their link.
  ['GET', '/api/v1/people'], ['PATCH', '/api/v1/me', { name: 'Robin' }], ...[
    ['GET', '/api/v1/people'], ['PATCH', '/api/v1/me', { name: '  Sam   Doe ' }], ['PATCH', '/api/v1/me', { color: 'teal' }], ['PATCH', '/api/v1/me', { color: 'pink' }], ['PATCH', '/api/v1/me', { name: '' }], ['PATCH', '/api/v1/me', { name: 'x'.repeat(41) }],
    ['POST', '/api/v1/invites', { name: 'Kim' }], ['POST', '/api/v1/invites', { name: 'sam doe' }], ['GET', '/api/v1/people'], ['GET', '/api/v1/invites/{code}'], ['GET', '/api/v1/invites/nothing'],
    ['PUT', `/api/v1/boards/${B.id}/people/{person}`, { role: 'read' }], ['PUT', `/api/v1/boards/${B.id}/people/{person}`, { role: 'write' }], ['PUT', `/api/v1/boards/${B.id}/people/{person}`, { role: 'write' }], ['PUT', `/api/v1/boards/${B.id}/people/${id(9)}`, { role: 'read' }], ['PUT', `/api/v1/boards/${B.id}/people/x`, { role: 'read' }], ['PUT', `/api/v1/boards/${B.id}/people/{person}`, { role: 'boss' }],
    ['PATCH', '/api/v1/cards/' + id(200), { assignee: '{person}' }], ['PATCH', '/api/v1/cards/' + B.cards[2], { assignee: 'Kim' }], ['PATCH', '/api/v1/cards/' + B.cards[3], { assignee: 'me' }],
    ['GET', '/api/v1/boards'], ['GET', '/api/v1/boards/' + B.id], ['POST', '/api/v1/people/{person}/invite'], ['POST', '/api/v1/invites/{code}/join', { email: 'kim', password: 'long enough for this' }], ['POST', '/api/v1/invites/{code}/join', { email: 'kim@example.com', password: 'short' }], ['POST', '/api/v1/invites/{code}/join', { name: 'Kim Lee', email: 'sam@example.com', password: 'long enough for this' }],
    ['PUT', `/api/v1/boards/${big.code}/people/{person}`, { role: 'admin' }], ['PATCH', '/api/v1/cards/' + big.cards[2], { assignee: 'kim' }], ['DELETE', `/api/v1/boards/${B.id}/people/{person}`], ['DELETE', `/api/v1/boards/${B.id}/people/{person}`], ['GET', `/api/v1/boards/${B.id}/activity`],
    ['POST', '/api/v1/people', { name: 'Lou' }], ['POST', '/api/v1/people/{person}/pick', {}], ['GET', '/api/v1/people/{person}/picture/x'], ['DELETE', '/api/v1/me/picture'],
    ['DELETE', '/api/v1/people/{person}'], ['DELETE', '/api/v1/people/{person}'], ['GET', '/api/v1/people'], ['GET', '/api/v1/settings/sign-in'], ['PATCH', '/api/v1/settings/sign-in', { localSignIn: 'skip' }], ['GET', '/api/v1/agents'], ['GET', '/api/v1/updates'],
  ].map((c) => [c[0], c[1], c[2], { Cookie: k.cookie, Authorization: '' }]),
  ['GET', '/api/v1/session', undefined, { Authorization: '' }], ['POST', '/api/v1/people', { name: 'Lou' }, { Authorization: '' }], ['POST', '/api/v1/people', { name: 'LOU', color: 'lime' }, { Authorization: '' }],
  // The message about what changed, and pictures from Gravatar
  ['PATCH', '/api/v1/me', { recap: false }, person], ['GET', '/api/v1/session', undefined, person], ['PATCH', '/api/v1/me', { recap: true }, person], ['PATCH', '/api/v1/me', { recap: 'no' }, person], ['PATCH', '/api/v1/me', { recap: false }, person],
  ...[{}, { email: ' SAM@example.com ' }, ...['moved', 'away', 'round', 'ill', 'text', 'large', 'nobody'].map((x) => ({ email: x + '@example.com' })), { email: 'nothing' }, { email: 'x'.repeat(300) }, { other: 1 }].map((body) => ['POST', '/api/v1/me/picture/gravatar', body, person]), ['POST', '/api/v1/me/picture/gravatar', {}],
  // An ID that was used before
  ...['Used', 'Again'].flatMap((name) => [['POST', '/api/v1/boards', { id: id(77), name }], ['POST', '/api/v1/boards', { id: id(77), name }], ['POST', `/api/v1/boards/${id(77)}/archive`], ['DELETE', `/api/v1/boards/${id(77)}`]]),
  // Who may add a first password. Zoe is new, and Eve picks her name.
  ...[
    ['zoe', 'POST', '/people', { name: 'Zoe' }], ['zoe', 'GET', '/session'], ['zoe', 'POST', '/me/ask'],
    ...[['zoe', 'ask'], ['zoe', 'never'], ['zoe', undefined, true], ['zoe', undefined, 'yes']].map(([who, localSignIn, hiddenIsLocal]) => [who, 'PUT', '/password', { email: 'zoe@example.com', password: 'long enough for this', localSignIn, hiddenIsLocal }]), ['zoe', 'PUT', '/password', { email: 'nothing', password: 'long enough for this', localSignIn: null }], ['zoe', 'GET', '/session'],
    ['eve', 'POST', '/people/{zoe}/pick', {}], ['eve', 'GET', '/session'], ['eve', 'PUT', '/password', { email: 'eve@example.com', password: 'long enough for this' }],
    ['zoe', 'POST', '/agents', { name: 'Codex' }], ['eve', 'POST', '/agents', { name: 'Script' }], ['eve', 'POST', '/me/ask'], ['eve', 'POST', '/me/ask'], ['eve', 'GET', '/session'], ['eve', 'GET', '/people/asks'], ['eve', 'POST', `/people/asks/${id(9)}`, { allow: true }], ['', 'POST', '/me/ask'], ['', 'GET', '/people/asks'],
    ['sam', 'GET', '/session'], ['sam', 'GET', '/people/asks'], ['sam', 'POST', `/people/asks/${id(9)}`, { allow: true }], ['sam', 'POST', '/people/asks/x', { allow: true }], ['sam', 'POST', '/people/asks/{ask}', { allow: 'yes' }], ['sam', 'POST', '/people/asks/{ask}', { allow: false }], ['sam', 'POST', '/people/asks/{ask}', { allow: false }],
    ['eve', 'GET', '/session'], ['eve', 'PATCH', '/me', { name: 'Zoe' }], ['eve', 'PUT', '/password', { email: 'eve@example.com', password: 'long enough for this' }], ['eve', 'POST', '/me/ask'], ['sam', 'GET', '/people/asks'], ['sam', 'POST', '/people/asks/{ask}', { allow: true }], ['sam', 'GET', '/people/asks'],
    ['eve', 'GET', '/session'], ['eve', 'GET', '/people'], ['sam', 'GET', '/people'], ['eve', 'DELETE', '/session'], ['eve', 'GET', '/session'], ['ada', 'POST', '/people/{zoe}/pick', {}], ['sam', 'PATCH', '/settings/sign-in', { localSignIn: 'ask' }],
    ...['zoe', 'ada', 'eve'].flatMap((x) => [[x, 'GET', '/session'], [x, 'GET', '/boards'], [x, 'PATCH', '/me', { name: 'Eve' }], [x, 'GET', '!/']]), ['ada', 'POST', '/me/ask'], ['ada', 'PUT', '/password', { email: 'eve@example.com', password: 'long enough for this' }], ['nobody', 'POST', '/me/ask'],
    ['zoe', 'DELETE', '/session'], ['zoe', 'GET', '/session'], ['zoe', 'PUT', '/password', { email: 'zoe@example.com', password: 'long enough for this' }], ['zoe', 'GET', '/session'], ['zoe', 'GET', '/agents'], ['zoe', 'DELETE', '/session'],
    ...['zoe', 'ada', 'eve'].map((x) => [x, 'GET', '/session']), ['sam', 'PATCH', '/settings/sign-in', { localSignIn: 'skip' }], ['eve', 'POST', '/people/{zoe}/pick', {}], ['eve', 'GET', '/session'],
    // Lea's board goes to the owner when Lea is removed, because the other admin never came in.
    ['lea', 'POST', '/people', { name: 'Lea' }], ['lea', 'GET', '/session'], ['lea', 'POST', '/boards', { id: id(78), name: 'Hers' }], ['sam', 'POST', '/invites', { name: 'Noor' }], ['lea', 'PUT', `/boards/${id(78)}/people/{person}`, { role: 'admin' }],
    ['sam', 'GET', `/boards/${id(78)}`], ['sam', 'DELETE', '/people/{lea}'], ['sam', 'GET', `/boards/${id(78)}`], ['sam', 'GET', '/boards'],
    // Max and Ivy delete their accounts. Max wants the name gone too.
    ['max', 'POST', '/people', { name: 'Max' }], ['ivy', 'POST', '/people', { name: 'Ivy' }], ['max', 'GET', '/session'], ['ivy', 'GET', '/session'], ['max', 'POST', '/boards', { id: id(80), name: 'Shared, <b>"&"</b>' }], ['max', 'POST', '/boards', { id: id(81), name: 'Alone' }],
    ['max', 'PUT', `/boards/${id(80)}/people/{ivy}`, { role: 'write' }], ['max', 'POST', `/boards/${id(81)}/move`, { first: true }], ['ivy', 'POST', `/boards/${id(81)}/move`, { first: true }], ['ivy', 'POST', `/boards/${id(80)}/move`, { first: true }], ['ivy', 'GET', '/boards'], ['max', 'GET', '/boards'], ['max', 'POST', '/invites', { name: 'Pat' }], ['max', 'PUT', `/boards/${id(80)}/people/{person}`, { role: 'admin' }], ['max', 'POST', `/boards/${id(80)}/lists`, { id: id(82), name: 'A list' }],
    ['max', 'POST', `/lists/${id(82)}/cards`, { id: id(83), title: 'By Max', description: 'Max wrote this', assignee: 'me' }], ['ivy', 'POST', `/cards/${id(83)}/comments`, { text: 'Thanks, Max' }], ['max', 'POST', `/cards/${id(83)}/comments`, { text: 'Max again\n\nand more' }], ['ivy', 'PATCH', `/cards/${id(83)}`, { assignee: 'me' }], ['ivy', 'PATCH', `/cards/${id(83)}`, { assignee: 'Max', description: 'Ivy wrote that' }], ['ivy', 'PATCH', `/cards/${id(83)}`, { assignee: '' }],
    ['max', 'GET', '/me/leaving'], ['ivy', 'GET', '/me/leaving'], ['sam', 'GET', '/me/leaving'], ['', 'GET', '/me/leaving'], ['nobody', 'GET', '/me/leaving'],
    ['sam', 'POST', '/me/delete', {}], ['sam', 'POST', '/me/delete', { password: 'correct horse battery' }], ['', 'POST', '/me/delete', {}], ['nobody', 'POST', '/me/delete', {}], ['max', 'POST', '/me/delete', { admins: { [id(80)]: id(9) } }], ['max', 'POST', '/me/delete', { admins: { [id(80)]: 7 } }], ['max', 'POST', '/me/delete', { admins: [] }],
    ['ivy', 'GET', '/me/export'], ['max', 'POST', '/me/delete', { forgetName: true, admins: { [id(80)]: '{ivy}', x: 'y' } }], ['max', 'GET', '/session'], ['ivy', 'GET', `/boards/${id(80)}`], ['ivy', 'GET', `/boards/${id(80)}/activity`], ['ivy', 'GET', `/cards/${id(83)}`], ['ivy', 'GET', `/cards/${id(83)}/history`], ['ivy', 'GET', '/people'],
    ['sam', 'GET', '/me/export'], ['', 'GET', '/me/export'], ['nobody', 'GET', '/me/export'], ['ivy', 'POST', '/me/delete'], ['ivy', 'POST', '/me/delete', {}], ['ivy', 'GET', '/session'], ['sam', 'GET', '/people'],
  ].map(([who, method, path, body]) => [method, path[0] === '!' ? path.slice(1) : '/api/v1' + path, body, who === 'sam' ? person : who ? { Authorization: '', who } : {}]),
  // Who is busy on a card
  ...[
    [person, 'POST', B.cards[0], { on: 'comment' }], [person, 'POST', B.cards[0], { on: 'comment' }], [person, 'POST', B.codes[0], { on: 'description', seconds: 900 }], [person, 'DELETE', B.cards[0]], [person, 'DELETE', B.cards[0]], [person, 'POST', big.cards[4], {}], [{}, 'POST', big.cards[4], {}], [person, 'POST', B.cards[0], { on: 'thinking', seconds: 1800 }],
    [person, 'POST', B.cards[0], { on: 'lunch' }], [person, 'POST', B.cards[0], { seconds: 0 }], [person, 'POST', B.cards[0], { seconds: 1801 }], [person, 'POST', B.cards[0]], [person, 'POST', id(9), {}], [person, 'POST', 'x', {}], [person, 'DELETE', id(9)], [{ Authorization: '' }, 'POST', B.cards[0], {}],
  ].map(([who, method, card, body]) => [method, `/api/v1/cards/${card}/working`, body, who]),
  ['PATCH', '/api/v1/cards/' + B.cards[0], { title: 'By another' }], ['PATCH', '/api/v1/cards/' + B.cards[0], { title: 'By Sam' }, person], ['POST', `/api/v1/cards/${big.cards[4]}/comments`, { text: 'There it is' }], ['POST', `/api/v1/cards/${big.cards[4]}/archive`],
  // Pages
  ['GET', '/join/x', undefined, { Authorization: '' }], ['GET', '/', undefined, { Authorization: '' }], ['GET', '/settings/you', undefined, { Authorization: '', Cookie: k.cookie }],
  ['GET', '/', undefined, { Authorization: '', Cookie: k.cookie }], ['GET', '/b/' + big.code, undefined, { Authorization: '', Cookie: k.cookie }], ['GET', '/b/' + big.codes[7], undefined, { Authorization: '', Cookie: k.cookie }], ['GET', '/b/NOPE', undefined, { Authorization: '', Cookie: k.cookie }], ['GET', '/b/' + big.code, undefined, { Authorization: '' }], ['GET', '/icon.svg'], ['GET', '/manifest.json'], ['GET', '/assets/none.js'],
]

const uuid = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/g
const time = /\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d(\.\d{1,6})?Z/g
const sorted = (v) => Array.isArray(v) ? v.map(sorted) : v && typeof v === 'object' ? Object.fromEntries(Object.keys(v).sort().map((x) => [x, sorted(v[x])])) : v
// What was added after the answers were recorded. Nothing here sets it, so only the values of a board and
// card that nobody changed are left out. Anything else is a difference.
const front = '-description checklist comments -attachments due'
const added = [`"cardFront":"${front}",`, '"dueSoon":7,', '"labels":[],"labelPlace":"under",', '"labelPlace":"under","labels":[],', `,"card_front":"${front}","due_soon":7`, ',"labels":"[]","label_place":"under"', ',"views":"[]"', ',"views":[]', '"views":[],', ',"due":null', ',"labels":null']
// The same in a file of an export, which is text in the answer.
const inFile = new RegExp(String.raw`,(\\+n *)?\\+"cardFront\\+": ?\\+"${front}\\+",(\\+n *)?\\+"dueSoon\\+": ?7,(\\+n *)?\\+"labels\\+": ?\[\],(\\+n *)?\\+"labelPlace\\+": ?\\+"under\\+",(\\+n *)?\\+"views\\+": ?\[\]`, 'g')
const recorded = (text) => added.reduce((t, x) => t.replaceAll(x, ''), text).replace(inFile, '')
/** The same for both, apart from new IDs and the time. */
function plain(seen, text) {
  return recorded(text).replace(time, (t) => seedTime.text(t) ?? (t > began ? 'NOW' : t)).replace(/"picture":"[\w-]{12}"/g, '"picture":"KEY"').replace(/kb_[\w-]{40}/g, 'KEY').replace(/"keyEnding":"[\w-]{4}"/g, '"keyEnding":"KEY"').replace(uuid, (u) => u.startsWith('0190a000') || u < k.edge ? u : (seen.get(u) ?? (seen.set(u, `new-${seen.size}`), seen.get(u))))
}
k.edge = new Date().getTime().toString(16).padStart(12, '0').replace(/^(.{8})(.{4})$/, '$1-$2')

async function run(name, port) {
  const s = await start(name, port, { env: { BOARDIE_LINK_TITLES: 'off', BOARDIE_GRAVATAR_URL: `http://127.0.0.1:${gravatar.address().port}/avatar/` } }), seen = new Map(), log = [], told = [], some = [], reset = []
  s.key = k.key
  const seq = (await s.send('GET', '/api/v1/boards/' + B.id)).json.seq
  const ends = [follow(s, '?after=' + seq, (e) => told.push(e)), follow(s, `?after=${seq - 60}&board=${big.code}`, (e) => some.push(e)), follow(s, '?after=99999999', (e) => reset.push(e))]
  await sleep(200)
  // Each server keeps sessions in its own way.
  const signed = await s.send('POST', '/api/v1/session', { email: 'sam@example.com', password: 'correct horse battery' }, { headers: { Authorization: '' } })
  const cookie = signed.headers['set-cookie'].map((c) => c.split(';')[0]).join('; ')
  const last = { person: '', code: '', from: '' }, jars = {}
  let calmly = false
  for (const [method, asked, body, given] of calls) {
    const path = asked.replace(/\{(\w+)\}/g, (_, x) => last[x])
    const who = given?.who, jar = who && (jars[who] ??= {})
    const headers = given?.Cookie === k.cookie ? { ...given, Cookie: cookie } : jar ? { Authorization: '', Cookie: Object.entries(jar).map((x) => x.join('=')).join('; '), 'User-Agent': 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) Chrome/150.0 Safari/537.36' } : given
    // Each of these is at an address of its own, so that they aren't counted as one.
    const from = jar && `127.0.0.${2 + Object.keys(jars).indexOf(who)}`
    // So that nothing about who is busy changes again before it is told.
    if (/working$/.test(path) || calmly) await sleep(30)
    calmly = /working$/.test(path)
    const sent = Date.now()
    const r = await s.send(method, path, body && typeof body === 'object' ? JSON.parse(JSON.stringify(body).replace(/\{(person|ivy)\}/g, (_, x) => last[x])) : body, { headers, from })
    if (r.json?.url && r.json.person) Object.assign(last, { person: r.json.person.id, code: r.json.url.split('/').pop() })
    if (r.json?.older?.from) last.from = r.json.older.from
    if (jar) for (const c of r.headers['set-cookie'] ?? []) { const [name, value] = c.split(';')[0].split('='); if (/Max-Age=0|1970/.test(c)) delete jar[name]; else jar[name] = value }
    if (['zoe', 'lea', 'max', 'ivy'].includes(who) && r.json?.person) last[who] = r.json.person.id
    if (path.endsWith('/people/asks') && r.json?.[0]) last.ask = r.json[0].id
    const boot = /id="boot">(.*?)<\/script>/s.exec(r.text)
    const h = Object.fromEntries(['content-type', 'boardie-seq', 'cache-control', 'x-content-type-options', 'referrer-policy', 'x-frame-options', 'cross-origin-opener-policy', 'www-authenticate', 'content-security-policy', 'content-encoding', 'content-disposition'].map((x) => [x, r.headers[x]]))
    const archive = h['content-type'] === 'application/zip' ? unzip(r.bytes) : undefined
    if (archive && path === '/api/v1/me/export') {
      // Check the actual export time and the complete filename first. Only the
      // day differs between a live download and the saved answer.
      const account = JSON.parse(archive.find(([name]) => name === 'account.json')[2])
      const at = Date.parse(account.exportedAt)
      assert.ok(at >= sent && at <= Date.now(), 'export timestamp outside the request')
      const filename = stamp => 'attachment; filename="boardie-' + stamp.slice(0, 10) + '.zip"'
      assert.equal(h['content-disposition'], filename(new Date(at).toISOString()))
      if (fixture) h['content-disposition'] = filename(fixture.recordedAt)
    }
    // What a search says since then: how the list looks, where the words are, and how many are in the archive.
    if (path.startsWith('/api/v1/cards?') && r.json?.cards) { delete r.json.archived; for (const c of r.json.cards) { delete c.found; assert.ok(c.listColor); delete c.listColor } }
    // What is wrong with a body that doesn't fit is worded by a library.
    const worded = r.status >= 400 && r.json?.errors
    log.push(plain(seen, JSON.stringify({ call: `${method} ${asked} ${JSON.stringify(body)?.slice(0, 200) ?? ''}`, status: r.status, h, json: worded ? 'errors' : sorted(r.json), boot: boot ? sorted(JSON.parse(boot[1])) : undefined, page: r.json ? undefined : archive ? JSON.stringify(archive).replace(/(picture\\": ?\\")[\w-]{12}/g, '$1KEY') : r.text.replace(boot?.[0], '').replaceAll(String(port), 'PORT') }).replaceAll(last.code || 'no code yet', 'CODE').replaceAll(`localhost:${port}`, 'HOST')))
  }
  await sleep(300)
  ends.forEach((e) => e())
  const events = [...told, ...some, ...reset].map((e) => plain(seen, JSON.stringify({ ...e, data: e.data && sorted(JSON.parse(e.data))})))
  await s.stop()
  const db = new DatabaseSync(s.data + '/boardie.db'), rows = []
  for (const t of ['boards', 'board_codes', 'lists', 'cards', 'checklists', 'checklist_items', 'comments', 'links', 'card_history', 'streams', 'events', 'people', 'board_people', 'unseen', 'agents', 'browsers']) for (const r of db.prepare(`SELECT * FROM ${t} ORDER BY ${t === 'events' ? 'seq' : 'rowid'}`.replace(/(streams|board_people|unseen) ORDER BY rowid/, '$1')).all()) {
    if (r.payload) r.payload = sorted(JSON.parse(r.payload))
    for (const c of ['created_at', 'at', 'archived_at', 'in_list_since', 'assigned_at', 'edited_at', 'last_active_at', 'invite_until', 'removed_at']) if (typeof r[c] === 'number') r[c] = seedTime.number(r[c]) ?? (r[c] / 1000 > Date.parse(began) ? 'NOW' : r[c])
    for (const c of ['password_hash', 'invite_hash', 'key_hash', 'key_ending', 'browser']) if (r[c]) r[c] = 'SECRET'
    if (r.picture) r.picture = 'KEY'
    rows.push(plain(seen, t + ' ' + JSON.stringify(r)))
  }
  if (db.prepare('PRAGMA integrity_check').get().integrity_check !== 'ok') throw new Error('the database is damaged')
  db.close()
  return { answers: log, events, rows }
}

const b = await run(other, 8211)
if (recording) {
  const fixture = JSON.parse(readFileSync(out + '/recording.json', 'utf8'))
  writeFileSync(fixturePath, packFixture({ ...fixture, expected: b }))
  console.log(`Recorded ${b.answers.length} answers, ${b.events.length} events, ${b.rows.length} rows from Go at ${fixture.commit}`)
  process.exit(0)
}
const a = expected
let wrong = 0
for (const part of Object.keys(a)) {
  if (a[part].length !== b[part].length) { wrong++; console.log(`${part}: ${a[part].length} from saved Go answers, ${b[part].length} from ${other}`) }
  a[part].forEach((x, i) => {
    if (x === b[part][i]) return
    if (++wrong > Number(process.env.SHOW ?? 8)) return
    const y = b[part][i] ?? '', at = Math.max(0, x.split('').findIndex((c, j) => c !== y[j]) - 60)
    console.log(`\n${part} ${i} ${x.slice(0, 160)}\n  go    …${x.slice(at, at + 260)}\n  ${other}  …${y.slice(at, at + 260)}`)
  })
}
console.log(wrong ? `${wrong} differences` : `${other} matches saved Go answers: ${a.answers.length} answers, ${a.events.length} events, ${a.rows.length} rows`)
process.exit(wrong ? 1 : 0)
