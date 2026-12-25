import { afterEach, beforeEach, expect, it, vi } from 'vitest'

type Heard = (e: { data: string }) => void
let on: Record<string, Heard>
const hello = (version?: string) => on.ping!({ data: JSON.stringify({ seq: 1, version }) })

async function open(version: string) {
  vi.resetModules()
  const store = await import('./store')
  store.start({ session: { state: 'open', version, update: { version: '0.9.0' } }, seq: 1 } as unknown as Parameters<typeof store.start>[0])
  return store
}

beforeEach(() => {
  for (const x of ['window', 'document']) vi.stubGlobal(x, Object.assign(Object.create(globalThis), { addEventListener() {} }))
  vi.stubGlobal('EventSource', class { constructor() { on = {} } addEventListener(what: string, go: Heard) { on[what] = go } close() {} })
})
afterEach(() => vi.unstubAllGlobals())

it('notices another version, newer or older, until the first one is back', async () => {
  const { installed, session } = await open('0.8.0')
  hello('0.8.0')
  on.ping!({ data: '{}' })
  expect(installed.value).toBe(null)
  expect(session.value.update).toBeDefined()
  hello('0.9.0')
  expect(installed.value).toEqual({ version: '0.9.0' })
  expect(session.value.update).toBeUndefined()
  hello('0.7.0')
  expect(installed.value).toEqual({ version: '0.7.0' })
  hello() // from before versions were said
  expect(installed.value).toEqual({ version: undefined })
  hello('0.8.0')
  expect(installed.value).toBe(null)
})

it('stays closed until there is yet another version', async () => {
  const { installed } = await open('0.8.0')
  hello('0.9.0')
  installed.value = null
  hello('0.9.0')
  expect(installed.value).toBe(null)
  hello('0.9.1')
  expect(installed.value).toEqual({ version: '0.9.1' })
})

it('waits until everything is saved', async () => {
  const { change, settled } = await open('0.8.0')
  hello('0.9.0')
  let save = (_: { data: undefined; seq: number }) => {}, ready = false
  change('The card', [], () => new Promise((go) => { save = go }))
  settled().then(() => { ready = true })
  await vi.waitFor(() => expect(save.length).toBe(1))
  await new Promise((go) => setTimeout(go, 20))
  expect(ready).toBe(false)
  save({ data: undefined, seq: 1 })
  await vi.waitFor(() => expect(ready).toBe(true))
})
