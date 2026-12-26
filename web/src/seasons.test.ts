import { afterEach, expect, test, vi } from 'vitest'

vi.stubGlobal('localStorage', { getItem: () => null })
const { season, south } = await import('./seasons')
const home = process.env.TZ
afterEach(() => { if (home === undefined) delete process.env.TZ; else process.env.TZ = home })

test('the seasons are the other way around in the southern half', () => {
  const winter = (below: boolean) => Array.from({ length: 12 }, (_, month) => month).filter((month) => season(month, below) === 0)
  expect(winter(false)).toEqual([0, 1, 11])
  expect(winter(true)).toEqual([5, 6, 7])
  expect([2, 5, 8].map((month) => season(month, false))).toEqual([1, 2, 3])
})

// The first ones change their clocks. The others don't. Dublin calls its winter time the special one.
test.each([
  ...['Australia/Sydney', 'Australia/Lord_Howe', 'Pacific/Auckland', 'America/Santiago', 'Australia/Brisbane', 'Australia/Perth', 'Africa/Johannesburg', 'America/Argentina/Buenos_Aires', 'America/Buenos_Aires', 'America/Sao_Paulo', 'America/Montevideo', 'America/Asuncion', 'America/Punta_Arenas'].map((zone) => [zone, true] as const),
  ...['America/Toronto', 'Europe/Paris', 'Europe/Dublin', 'Africa/Casablanca', 'Asia/Tokyo', 'Asia/Kolkata', 'America/Phoenix', 'Atlantic/Reykjavik', 'UTC'].map((zone) => [zone, false] as const),
])('%s is in the southern half: %s', (zone, below) => {
  process.env.TZ = zone
  expect(south(zone, 2027)).toBe(below)
})
