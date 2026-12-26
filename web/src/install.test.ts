import { afterEach, beforeEach, expect, it, vi } from 'vitest'

let kept: Map<string, string>
const on: Record<string, (e: unknown) => void> = {}
beforeEach(() => {
  kept = new Map()
  vi.stubGlobal('localStorage', { getItem: (k: string) => kept.get(k) ?? null, setItem: (k: string, v: string) => { kept.set(k, v) } })
  vi.stubGlobal('addEventListener', (what: string, go: () => void) => { on[what] = go })
  vi.useFakeTimers({ now: new Date('2026-12-01') })
})
afterEach(() => { vi.unstubAllGlobals(); vi.useRealTimers() })

async function open(day: string, { vendor = 'Google Inc.', touch = false, app = false } = {}) {
  vi.setSystemTime(new Date(day)); vi.resetModules()
  vi.stubGlobal('navigator', { vendor })
  vi.stubGlobal('matchMedia', (q: string) => ({ matches: q.includes('standalone') ? app : touch }))
  return import('./install')
}

it('waits a few days, and never comes back once it was answered', async () => {
  expect((await open('2026-12-01')).suggest.value).toBe(false)
  expect((await open('2026-12-02')).suggest.value).toBe(false)
  const now = await open('2026-12-04')
  expect(now.suggest.value).toBe(true)
  now.answered()
  expect(now.suggest.value).toBe(false)
  expect((await open('2027-12-04')).suggest.value).toBe(false)
})

it('asks with the question of the browser, once', async () => {
  const { offer, install } = await open('2026-12-01')
  const prompt = vi.fn()
  on.beforeinstallprompt!({ prompt })
  install(); install()
  expect(prompt).toHaveBeenCalledTimes(1)
  expect(offer.value).toBeUndefined()
})

it('explains it on Apple devices, but not in its own window', async () => {
  const vendor = 'Apple Computer, Inc.'
  expect((await open('2026-12-01', { vendor, touch: true })).apple).toBe(true)
  expect((await open('2026-12-01', { vendor })).apple).toBe(true)
  expect((await open('2026-12-01', { vendor, touch: true, app: true })).apple).toBe(false)
  expect((await open('2026-12-01')).apple).toBe(false)
})

it('says where it goes, and never calls it an app', async () => {
  expect((await open('2026-12-01', { touch: true })).title).toBe('Add Boardie to your Home Screen')
  expect((await open('2026-12-01')).title).toBe('Open Boardie in its own window')
})
