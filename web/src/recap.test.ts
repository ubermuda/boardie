import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import type { Event } from './types'

// A window, a server and a clock, as far as the recap needs them.
type Heard = (e: { data: string; target?: unknown }) => void
let page: { hidden: boolean; focus: boolean }, on: Record<string, Heard[]>, streams: Stream[], journal: Event[], head: number, unseen: Set<number>, posts: string[], broken: boolean
class Stream {
  on: Record<string, Heard> = {}; open = true
  constructor(public url: string) { streams.push(this) }
  addEventListener(what: string, go: Heard) { this.on[what] = go }
  close() { this.open = false }
  hello() { this.on.ping!({ data: JSON.stringify({ seq: head }) }); const after = +this.url.split('after=')[1]!; for (const e of journal) if (e.seq > after) this.on.change!({ data: JSON.stringify(e) }) }
}
const fire = (what: string) => { for (const go of on[what] ?? []) go({ data: '', target: globalThis.window }) }
const settle = () => vi.advanceTimersByTimeAsync(1)
const event = (did: string[] | undefined, more: Partial<Event> = {}): Event => ({ seq: ++head, type: 'card.updated', boardId: 'b', cardId: 'c', title: 'Card', actor: { name: 'Claude', automated: true }, at: '', changes: [], ...(did && { did }), ...more }) as unknown as Event
const push = (e: Event) => { const s = streams.at(-1); if (s?.open) s.on.change!({ data: JSON.stringify(e) }) }
function happen(did: string[] | undefined, more?: Partial<Event>) {
  const e = event(did, more); journal.push(e)
  if (e.actor.automated && e.did) unseen.add(e.seq)
  push(e)
}
const blur = () => { page.focus = false; fire('blur') }, focus = async () => { page.focus = true; fire('focus'); await settle() }

/** Something was seen, here or on another device. */
function see(after: number, through: number) {
  for (const seq of unseen) if (seq > after && seq <= through) unseen.delete(seq)
  const e = event(undefined, { type: 'activity.seen', actor: { name: 'Owner', automated: false }, seen: { after, through } } as Partial<Event>)
  journal.push(e); push(e)
}
async function answer(path: string, init?: RequestInit) {
  if (broken) throw new TypeError('offline')
  if (init?.method === 'POST') { const r = JSON.parse(init.body as string); posts.push(`${r.after}-${r.through}`); see(r.after, r.through); return new Response(null, { status: 204 }) }
  const before = /activity\?before=(\d+)$/.exec(path)?.[1]
  if (before) return Response.json({ seq: head, events: journal.filter((e) => e.did && (!+before || e.seq < +before)).slice(-500) })
  if (!path.endsWith('?unseen=true')) throw new Error(path)
  return Response.json({ seq: head, events: journal.filter((e) => e.boardId === 'b' && unseen.has(e.seq)) })
}
const moment = () => vi.advanceTimersByTimeAsync(1600)

/** Opens the page anew. */
async function open() {
  vi.resetModules()
  on = {}
  const store = await import('./store'), recap = await import('./recap')
  store.start({ session: { state: 'open' }, seq: head } as Parameters<typeof store.start>[0])
  recap.startRecap()
  streams.at(-1)!.hello()
  recap.watch('b')
  await settle()
  const told = () => recap.lines.value.map((l) => l.did)
  return { recap, told, store }
}

beforeEach(() => {
  vi.useFakeTimers()
  page = { hidden: false, focus: true }; streams = []; journal = []; head = 10; unseen = new Set(); posts = []; broken = false
  const listen = (what: string, go: Heard) => { (on[what] ??= []).push(go) }
  vi.stubGlobal('window', globalThis)
  vi.stubGlobal('addEventListener', listen)
  vi.stubGlobal('document', { get hidden() { return page.hidden }, hasFocus: () => page.focus, addEventListener: listen })
  vi.stubGlobal('EventSource', Stream)
  vi.stubGlobal('fetch', answer)
})
afterEach(() => { vi.useRealTimers(); vi.unstubAllGlobals() })

it('tells what agents did while the window was not in front, until it is closed', async () => {
  const { recap, told } = await open()
  happen(['moved this card to Done'])
  await moment()
  expect(told()).toEqual([])
  blur()
  happen(['commented'])
  happen(undefined) // not worth telling
  happen(['archived this card'], { actor: { name: 'Owner', automated: false } as Event['actor'] })
  happen(['commented'], { boardId: 'other' })
  happen(['ticked “b”'])
  happen(['commented'])
  happen(['ticked “b”'])
  await moment()
  // Every comment counts, and the rest once.
  expect(told()).toEqual(['ticked “b”', 'commented', 'commented'])
  await focus()
  happen(['ticked “a”'])
  await moment()
  expect(told()).toHaveLength(3)
  await recap.dismiss()
  expect(told()).toEqual([])
  expect((await open()).told()).toEqual([])
})

it('says what was seen here in one go, and at once when the window is left', async () => {
  await open()
  happen(['a']); happen(['b']); happen(['c'])
  expect(posts).toEqual([])
  await vi.advanceTimersByTimeAsync(500)
  expect(posts).toEqual(['10-13'])
  happen(['d'])
  blur()
  expect(posts).toEqual(['10-13', '14-15'])
  expect([...unseen]).toEqual([])
})

it('tells nothing that was seen or closed on another device', async () => {
  const { told } = await open()
  blur()
  happen(['a'])
  await vi.advanceTimersByTimeAsync(600)
  see(head - 1, head) // the other device has the board in front
  await moment()
  expect(told()).toEqual([])
  happen(['b'])
  await moment()
  expect(told()).toEqual(['b']) // it went to sleep, and says nothing any more
  happen(['c'])
  see(0, head - 1)
  expect(told()).toEqual([])
  await moment()
  expect(told()).toEqual(['c']) // came in while the message was being closed there
})

it('tells what nobody has seen yet when the board opens', async () => {
  happen(['a']); happen(['b'])
  see(10, 11)
  const { told } = await open()
  expect(told()).toEqual(['b'])
  happen(['c'])
  await moment()
  expect(told()).toEqual(['b'])
  expect([...unseen]).toEqual([12])
})

it('lights up when more comes in, once for several in a row', async () => {
  const { recap } = await open(), lit = () => recap.fresh.value && `${recap.fresh.value.touch} after ${recap.fresh.value.after}`
  blur()
  happen(['a']); happen(['b'])
  await moment()
  expect(lit()).toBe(null) // it only just appeared
  await moment()
  happen(['c'])
  await moment()
  expect(lit()).toBe('hot after 12')
  await vi.advanceTimersByTimeAsync(500)
  happen(['d'])
  await vi.advanceTimersByTimeAsync(1500)
  expect(lit()).toBe('hot after 12')
  await vi.advanceTimersByTimeAsync(2000)
  expect(lit()).toBe('hot after 12')
  await vi.advanceTimersByTimeAsync(700)
  expect(lit()).toBe('cool after 12')
  await vi.advanceTimersByTimeAsync(400)
  expect(lit()).toBe(null)
  // In the background it waits until somebody can see it.
  page.hidden = true; fire('visibilitychange')
  happen(['e'])
  await vi.advanceTimersByTimeAsync(10_000)
  expect(lit()).toBe('hot after 14')
  page.hidden = false; fire('visibilitychange')
  await vi.advanceTimersByTimeAsync(3100)
  expect(lit()).toBe(null)
  happen(['f'])
  await moment()
  await recap.dismiss()
  expect(lit()).toBe(null)
})

it('leaves out what is seen while the page is loading', async () => {
  happen(['a'])
  const slow = answer
  vi.stubGlobal('fetch', async (path: string, init?: RequestInit) => { const a = await slow(path, init); if (!init?.method || init.method === 'GET') await new Promise((go) => setTimeout(go, 100)); return a })
  const { told } = await open()
  see(0, 11)
  await moment()
  expect(told()).toEqual([])
})

it('brings the message back when closing it fails', async () => {
  const { recap, told, store } = await open()
  blur()
  happen(['a'])
  await moment()
  broken = true
  await recap.dismiss()
  expect(told()).toEqual(['a'])
  expect(store.problem.value).toMatch('can’t be reached')
})

it('tells after a while of nothing', async () => {
  const { told } = await open()
  for (let i = 0; i < 21; i++) { streams.at(-1)!.on.ping!({ data: '{}' }); await vi.advanceTimersByTimeAsync(15_000) }
  happen(['commented'])
  await moment()
  expect(told()).toEqual(['commented'])
  fire('pointermove'); await settle()
  happen(['ticked “a”'])
  await moment()
  expect(told()).toEqual(['commented'])
})

it('tells what happened while the computer slept', async () => {
  const { told } = await open()
  // The clock moves on, but no timer runs.
  vi.setSystemTime(Date.now() + 6 * 3600_000)
  happen(['commented'])
  await moment()
  expect(posts).toEqual([])
  expect(told()).toEqual(['commented'])
})

it('counts what a hidden tab missed as away', async () => {
  const { told } = await open()
  page.hidden = true; blur(); fire('visibilitychange')
  await vi.advanceTimersByTimeAsync(61_000)
  expect(streams.at(-1)!.open).toBe(false)
  happen(['commented'])
  await moment()
  expect(told()).toEqual([])
  page.hidden = false; page.focus = true; fire('visibilitychange'); fire('focus')
  await settle()
  streams.at(-1)!.hello()
  await settle()
  happen(['ticked “later”'])
  await moment()
  expect(told()).toEqual(['commented'])
})

it('still tells after the server went back to a backup', async () => {
  const { told } = await open()
  head = 3
  streams.at(-1)!.on.reset!({ data: '{"seq":3}' })
  await settle()
  blur()
  happen(['commented'])
  await moment()
  expect(told()).toEqual(['commented'])
})

it('starts over once the open message is folded up', async () => {
  const { recap, told } = await open()
  blur()
  happen(['a'])
  await moment()
  await focus()
  recap.show()
  expect(posts).toEqual([])
  expect(told()).toEqual(['a'])
  await recap.dismiss()
  expect(posts).toEqual(['0-11'])
  expect(told()).toEqual([])
  expect(recap.opened.value).toBe(false)
  blur()
  happen(['b'])
  await moment()
  expect(told()).toEqual(['b'])
})

it('starts over when the board is left with the message open', async () => {
  const { recap, told } = await open()
  const stay = async (min: number) => { for (let i = 0; i < min * 4; i++) { streams.at(-1)!.on.ping!({ data: '{}' }); await vi.advanceTimersByTimeAsync(15_000) } }
  const read = async () => { blur(); happen(['a']); await moment(); await focus(); recap.show(); posts = [] }
  await read()
  blur() // another window may be next to it
  expect(told()).toEqual(['a'])
  page.hidden = true; fire('visibilitychange'); await settle()
  expect([posts.length, told(), unseen.size]).toEqual([1, [], 0])
  page.hidden = false; fire('visibilitychange')
  await read()
  await stay(5)
  expect([posts.length, told(), unseen.size]).toEqual([1, [], 0])
  await read()
  recap.watch(undefined); await settle()
  expect([posts.length, told(), unseen.size]).toEqual([1, [], 0])
})

it('keeps what came into the open message after the window was left', async () => {
  const { recap, told } = await open()
  blur()
  happen(['a'])
  await moment()
  await focus()
  recap.show()
  blur()
  happen(['b'])
  await moment()
  expect(told()).toEqual(['b', 'a'])
  page.hidden = true; fire('visibilitychange'); await settle()
  expect(told()).toEqual(['b'])
  expect(recap.opened.value).toBe(false)
  expect([...unseen]).toEqual([head - 1])
})

it('keeps counting while nobody opens it', async () => {
  const { told } = await open()
  for (const did of ['a', 'b']) {
    blur()
    happen([did])
    page.hidden = true; fire('visibilitychange')
    await moment()
    page.hidden = false; fire('visibilitychange')
    await focus()
  }
  expect(told()).toEqual(['b', 'a'])
})

it('shows the recent changes, and what of them is new', async () => {
  const { recap, told } = await open(), before = () => recap.earlier.value.map((l) => l.did)
  happen(['a'])
  happen(['mine'], { actor: { name: 'Owner', automated: false } as Event['actor'] })
  await moment()
  blur()
  happen(['b'])
  await moment()
  await focus()
  await recap.recall()
  expect([told(), before()]).toEqual([['b'], ['a']])
  happen(['c']) // in front of somebody
  await moment()
  expect([told(), before()]).toEqual([['b'], ['c', 'a']])
  see(0, head) // closed on another device
  expect([told(), before(), recap.opened.value]).toEqual([[], ['c', 'b', 'a'], true])
  await recap.dismiss()
  expect([recap.recent.value, recap.opened.value]).toEqual([null, false])
  posts = []
  await recap.recall()
  expect(before()).toEqual(['c', 'b', 'a'])
  await recap.dismiss()
  expect(posts).toEqual([])
})

it('goes further back in the recent changes', async () => {
  const { recap } = await open()
  for (let i = 1; i <= 501; i++) happen(['change ' + i])
  await moment()
  await recap.recall()
  expect([recap.earlier.value.length, recap.recent.value!.more]).toEqual([500, true])
  await recap.recall()
  expect([recap.earlier.value.length, recap.recent.value!.more]).toEqual([501, false])
  expect(recap.earlier.value.at(-1)!.did).toBe('change 1')
})

it('closes the recent changes when they can’t be loaded', async () => {
  const { recap, store } = await open()
  broken = true
  await recap.recall()
  expect([recap.recent.value, recap.opened.value]).toEqual([null, false])
  expect(store.problem.value).toMatch('can’t be reached')
})

it('tells what other people did, and says "you" about the person', async () => {
  const { told, store } = await open()
  store.session.value = { ...store.session.value, person: { id: 'me' } } as typeof store.session.value
  blur()
  const sam = { name: 'Sam', personId: 'them', automated: false }
  happen(['shared this board with Linda'], { type: 'board.shared', cardId: undefined, actor: sam, changes: [{ kind: 'member', id: 'me' }] } as Partial<Event>)
  happen(['shared this board with Kim'], { type: 'board.shared', cardId: undefined, actor: sam, changes: [{ kind: 'member', id: 'kim' }] } as Partial<Event>)
  happen(['commented'], { actor: { name: 'Linda', personId: 'me', automated: false } })
  await moment()
  expect(told().toSorted()).toEqual(['shared this board with Kim', 'shared this board with you'])
})

it('says what happens on the board to screen readers, for a while', async () => {
  const { recap, store } = await open()
  store.session.value = { ...store.session.value, person: { id: 'me' } } as typeof store.session.value
  const me = { actor: { name: 'Owner', personId: 'me', automated: false } as Event['actor'] }
  const said = async () => { await vi.advanceTimersByTimeAsync(500); return recap.news.value.map((n) => n.line.did) }
  happen(['ticked “a”'], me)
  happen(['commented'])
  expect(recap.news.value).toEqual([])
  expect(await said()).toEqual(['ticked “a”', 'commented'])
  await vi.advanceTimersByTimeAsync(5000)
  expect(recap.news.value).toEqual([])
  happen(undefined, { ...me, type: 'card.moved' }) // up or down in its list
  happen(undefined, { type: 'card.moved' }) // by somebody else, that is nothing to tell
  happen(['archived this card'], { ...me, type: 'card.archived' }) // the message in the corner says it
  happen(['commented'], { boardId: 'other' })
  expect(await said()).toEqual(['moved this card'])
})
