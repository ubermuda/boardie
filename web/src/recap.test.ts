import { afterEach, beforeEach, expect, it, vi } from 'vitest'
import type { Event } from './types'

// A window, a server and a clock, as far as the recap needs them.
type Heard = (e: { data: string; target?: unknown }) => void
let page: { hidden: boolean; focus: boolean }, on: Record<string, Heard[]>, streams: Stream[], kept: Map<string, string>, journal: Event[], head: number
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
function happen(did: string[] | undefined, more?: Partial<Event>) {
  const e = event(did, more); journal.push(e)
  const s = streams.at(-1)
  if (s?.open) s.on.change!({ data: JSON.stringify(e) })
}
const blur = () => { page.focus = false; fire('blur') }, focus = async () => { page.focus = true; fire('focus'); await settle() }

/** Opens the page anew, with what this browser remembers. */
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
  return { recap, told, me: (await import('./api')).caller.id }
}

beforeEach(() => {
  vi.useFakeTimers()
  page = { hidden: false, focus: true }; streams = []; kept = new Map(); journal = []; head = 10
  const listen = (what: string, go: Heard) => { (on[what] ??= []).push(go) }
  vi.stubGlobal('window', globalThis)
  vi.stubGlobal('addEventListener', listen)
  vi.stubGlobal('document', { get hidden() { return page.hidden }, hasFocus: () => page.focus, addEventListener: listen })
  vi.stubGlobal('localStorage', { getItem: (k: string) => kept.get(k) ?? null, setItem: (k: string, v: string) => { kept.set(k, v) } })
  vi.stubGlobal('EventSource', Stream)
  vi.stubGlobal('fetch', async (path: string) => Response.json({ seq: head, events: journal.filter((e) => e.did && e.seq > +path.split('after=')[1]!) }))
})
afterEach(() => { vi.useRealTimers(); vi.unstubAllGlobals() })

it('tells what happened while the window was not in front, until it is closed', async () => {
  const { recap, told, me } = await open()
  happen(['moved this card to Done'])
  expect(told()).toEqual([])
  blur()
  happen(['commented'])
  happen(undefined) // not worth telling
  happen(['archived this card'], { client: me })
  happen(['commented'], { boardId: 'other' })
  happen(['commented'])
  expect(told()).toEqual(['commented'])
  await focus()
  happen(['ticked “a”'])
  expect(told()).toEqual(['commented'])
  recap.dismiss()
  expect(told()).toEqual([])
  expect((await open()).told()).toEqual([])
})

it('tells after a while of nothing', async () => {
  const { told } = await open()
  for (let i = 0; i < 21; i++) { streams.at(-1)!.on.ping!({ data: '{}' }); await vi.advanceTimersByTimeAsync(15_000) }
  happen(['commented'])
  expect(told()).toEqual(['commented'])
  fire('pointermove'); await settle()
  happen(['ticked “a”'])
  expect(told()).toEqual(['commented'])
})

it('keeps the recap when the page is opened again, and tells what happened in between', async () => {
  let { told } = await open()
  blur()
  happen(['commented'])
  await focus()
  happen(['ticked “seen”'])
  blur()
  streams.at(-1)!.close()
  happen(['renamed the list A to B'], { cardId: undefined })
  page.focus = true;
  ({ told } = await open())
  expect(told()).toEqual(['renamed the list A to B', 'commented'])
})

it('counts what a hidden tab missed as away', async () => {
  const { told } = await open()
  page.hidden = true; blur(); fire('visibilitychange')
  await vi.advanceTimersByTimeAsync(61_000)
  expect(streams.at(-1)!.open).toBe(false)
  happen(['commented'])
  expect(told()).toEqual([])
  page.hidden = false; page.focus = true; fire('visibilitychange'); fire('focus')
  await settle()
  streams.at(-1)!.hello()
  await settle()
  happen(['ticked “later”'])
  expect(told()).toEqual(['commented'])
})

it('says nothing on a first visit, or after the server went back to a backup', async () => {
  happen(['commented'])
  expect((await open()).told()).toEqual([])
  kept.set('seen:b', '[99]')
  const { told } = await open()
  blur()
  happen(['commented'])
  expect(told()).toEqual(['commented'])
})
