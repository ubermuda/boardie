// The day a card is due. It has no time, so what is late goes by the clock of whoever is looking.
import { signal } from '@preact/signals'

const now = () => { const d = new Date(); return new Date(+d - d.getTimezoneOffset() * 6e4).toISOString().slice(0, 10) }
/** Such as 2027-01-15, like all days here. */
export const today = signal(now())
setInterval(() => { today.value = now() }, 3e4)
/** The day that many days later. */
export const later = (day: string, by: number) => new Date(Date.parse(day) + by * 864e5).toISOString().slice(0, 10)
/** How many days are left. Below 0 it is late. */
export const daysTo = (day: string) => (Date.parse(day) - Date.parse(today.value)) / 864e5
export const written = (day: string, how: Intl.DateTimeFormatOptions) => new Date(day).toLocaleDateString(undefined, { timeZone: 'UTC', ...how })

/** What a card says about its date. One that is done is never late. */
export function dueText(day: string, done?: boolean) {
  const n = daysTo(day)
  if (n < 0 && !done) return n < -1 ? -n + ' days late' : '1 day late'
  if (n >= 0 && n < 7) return n > 1 ? written(day, { weekday: 'long' }) : n ? 'Tomorrow' : 'Today'
  return written(day, { month: 'short', day: 'numeric', ...(Math.abs(n) > 180 && day.slice(0, 4) !== today.value.slice(0, 4) && { year: 'numeric' }) })
}
