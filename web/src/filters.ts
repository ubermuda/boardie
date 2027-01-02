// What a board is filtered by, as in its address: ?label=bug&label=beta&person=…&due=late&text=export.
// Several of a kind mean any of them, and another kind narrows it. With labels=all, a card
// needs every label. filter.tsx has what people see of it.
import { signal } from '@preact/signals'
import { split } from './labels'
import { daysTo } from './due'
import type { ActorRef, Card, View } from './types'

/** Such as label=bug, person= with an ID, nobody, or me for whoever is looking, due=late or due=soon, text= with words, and labels=all. */
export type Pick = string
export const every = 'labels=all'
export const parts = (p: Pick): [kind: string, value: string] => { const i = p.indexOf('='); return [p.slice(0, i), p.slice(i + 1)] }
/** What an address says. What isn't a filter is left out. */
export const read = (search: string): Pick[] => [...new Set([...new URLSearchParams(search)].map((x) => x.join('=')))].filter((p) => /^((label|person|text)=.|due=(late|soon)$|labels=all$)/.test(p))
export const written = (all: Pick[]) => all.length ? '?' + `${new URLSearchParams(all.map(parts))}`.replaceAll('%3A', ':') : ''

export const keyOf = (a: ActorRef | undefined) => a?.agentId ?? a?.personId ?? ''
/** The same as what the color of a date says. What is done is neither. */
export const dueOf = (c: Card, done: boolean, soon: number) => { const n = c.due && !done ? daysTo(c.due) : Infinity; return n < 0 ? 'late' : n <= soon ? 'soon' : '' }
/** The cards with some words anywhere, by `place`, as far as the server said. texts.ts asks it. */
export const hits = signal<ReadonlyMap<string, ReadonlySet<string>>>(new Map())
export const place = (board: string, words: string) => board + words.toLowerCase()
/** A name also finds its values: bug has bug:frontend. */
const has = (p: Pick, c: Card, due: string, me?: string) => { const [kind, v] = parts(p); return kind === 'text' ? v.toLowerCase().split(' ').every((w) => c.title.toLowerCase().includes(w)) || !!hits.value.get(place(c.boardId, v))?.has(c.id) : kind === 'label' ? !!c.labels?.some((l) => l === v || split(l)[0] === v) : (kind === 'due' ? due : keyOf(c.assignee) || 'nobody') === (p === 'person=me' ? me : v) }
type Sieve = Omit<View, 'id' | 'name' | 'slug' | 'cardsPerList'>
/** What a view filters by. */
export const picksOf = (v: Sieve): Pick[] => [...v.labels.map((x) => 'label=' + x), ...v.people.map((x) => 'person=' + x), ...v.due.map((x) => 'due=' + x), ...(v.text ? ['text=' + v.text] : []), ...(v.allLabels ? [every] : [])]
/** The same filter, for a view. */
export const viewOf = (all: Pick[]): Sieve => { const of = (kind: string) => all.filter((p) => p.startsWith(kind + '=')).map((p) => parts(p)[1]); return { labels: of('label'), allLabels: all.includes(every), people: of('person'), due: of('due') as View['due'], text: of('text')[0] ?? '' } }
export const same = (a: Pick[], b: Pick[]) => a.length === b.length && a.every((p) => b.includes(p))
/** `me` is the ID of whoever is looking. */
export function fits(all: Pick[], c: Card, due: string, me?: string) {
  const each = all.includes(every)
  return all.every((p) => p === every || has(p, c, due, me) || !(each && p.startsWith('label=')) && all.some((q) => parts(q)[0] === parts(p)[0] && has(q, c, due, me)))
}
/** What a new card gets: each label and person that the filter asks for, where that is only one. */
export function given(all: Pick[]) {
  const { labels, people } = viewOf(all)
  return { labels: labels.length < 2 || all.includes(every) ? labels : [], person: people.length === 1 && people[0] !== 'nobody' ? people[0] : undefined }
}
