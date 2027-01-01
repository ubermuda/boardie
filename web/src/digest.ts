// Sums up what was done while nobody was looking: one short line for each card,
// and the cards together by what happened to them.
import type { Line, Place } from './recap'
import type { ActorRef } from './types'

/** One thing that happened to a card. `like` is what the server writes for it, which has an icon. */
export interface Fact { text: string; place?: Place | undefined; like: string }
type Kind = 'moved' | 'new' | 'restored' | 'archived' | 'deleted' | 'comments' | 'small'
export interface Sum {
  id: string; /** The latest event about it. */ seq: number; title: string; code?: string | undefined; gone: boolean; at: string; actors: ActorRef[]
  /** The most important one comes first. */
  facts: Fact[]
  /** Where it moved to. */
  to?: Place | undefined
  kinds: Kind[]
  /** What was written in comments, or what each small edit did, the latest first. */
  notes: Note[]
}
/** `quote` is a part of what was written. */
export interface Note { text?: string; quote?: string | undefined }

const n_ = (n: number, one: string, more = one + 's') => `${n} ${n === 1 ? one : more}`

// What can happen more than once, the most important first. The words are those the server
// writes. What isn't here is told in its own words.
const counted: [RegExp, (n: number) => string][] = [
  [/^commented/, (n) => n_(n, 'comment')],
  [/^ticked /, (n) => n_(n, 'item') + ' ticked'],
  [/^unticked /, (n) => n_(n, 'item') + ' unticked'],
  [/^added “/, (n) => n_(n, 'item') + ' added'],
  [/^changed the item /, (n) => n_(n, 'item') + ' changed'],
  [/^removed the item /, (n) => n_(n, 'item') + ' removed'],
  [/^added the checklist /, (n) => n_(n, 'checklist') + ' added'],
  [/^renamed the checklist /, (n) => n_(n, 'checklist') + ' renamed'],
  [/^removed the checklist /, (n) => n_(n, 'checklist') + ' removed'],
  [/^added the link /, (n) => n_(n, 'link') + ' added'],
  [/^removed the link /, (n) => n_(n, 'link') + ' removed'],
  [/^added the label /, (n) => n_(n, 'label') + ' added'],
  [/^changed the label /, (n) => n_(n, 'label') + ' changed'],
  [/^removed the label /, (n) => n_(n, 'label') + ' removed'],
  [/^attached /, (n) => n_(n, 'file') + ' attached'],
  [/^removed (?!the (?:description|due date)$|.* from this card$)/s, (n) => n_(n, 'file') + ' removed'],
  [/^(added a|changed the|removed the|restored an earlier) description/, () => ''],
  [/^renamed this card/, () => 'renamed'],
  [/^edited a comment/, (n) => n_(n, 'comment edit')],
  [/^deleted a comment/, (n) => n_(n, 'comment') + ' deleted'],
]
const known = /^(moved|added|archived|restored|deleted) this card/
/** Whether this has words of its own here. */
export const told = (did: string) => known.test(did) || counted.some(([words]) => words.test(did))

/** Of several changes of the description only the outcome counts. `all` has the latest first. */
function described(all: string[]) {
  const last = all[0]!
  return 'description ' + (last.startsWith('removed') ? 'removed' : all.some((d) => d.startsWith('added')) ? 'added' : last.startsWith('restored') ? 'restored' : 'changed')
}

export function actorsOf(lines: Line[]): ActorRef[] {
  const all = new Map<string, ActorRef>()
  // Whoever came first stays first, also when more happens.
  for (const l of lines.toReversed()) all.set(l.actor.agentId ?? l.actor.personId ?? l.actor.name, l.actor)
  return [...all.values()]
}

/** What the card alone doesn't tell. `lines` has the latest first. */
function notesOf(kind: Kind, lines: Line[]): Note[] {
  const gone = new Set(lines.filter((l) => l.did.startsWith('deleted a comment')).map((l) => l.comment)), told = new Set<string>()
  const once = (what: string) => !told.has(what) && !!told.add(what)
  if (kind === 'comments') {
    const written = lines.filter((l) => l.excerpt && l.comment && !gone.has(l.comment) && once(l.comment)).map((l) => ({ quote: l.excerpt }))
    return written.length || !gone.size ? written : [{ text: 'deleted again' }]
  }
  if (kind !== 'small') return []
  const about = lines.map((l) => l.did).filter((did) => /description$/.test(did))
  return lines.flatMap((l): Note[] => {
    if (/description$/.test(l.did)) return once('description') ? [{ text: described(about), quote: l.excerpt }] : []
    // The oldest one has the name that the owner knows.
    if (l.did.startsWith('renamed this card')) return once('name') ? [{ text: lines.findLast((x) => x.did.startsWith('renamed this card'))!.did.replace(' this card', '') }] : []
    // One that was added and ticked is only told once.
    const item = /^(?:(?:un)?ticked|added) (“.*”)/s.exec(l.did)?.[1]
    if (item !== undefined) return once('item ' + item) ? [{ text: l.did }] : []
    if (l.did.startsWith('edited a comment')) return !gone.has(l.comment) && once(l.comment ?? l.at) ? [{ text: l.did, quote: l.excerpt }] : []
    return [{ text: l.did }]
  })
}

/** What happened to one card, with the latest first. */
function sum(id: string, lines: Line[]): Sum {
  const first = lines[0]!, find = (words: RegExp) => lines.find((l) => words.test(l.did))
  const end = find(/^(archived|restored|deleted) this card/), moved = find(/^moved this card/), added = find(/^added this card/)
  const to = moved?.place
  const facts: Fact[] = []
  if (end) facts.push({ text: end.did.split(' ')[0]!, like: end.did })
  if (moved) facts.push({ text: 'moved to', place: to, like: moved.did })
  if (added) facts.push({ text: added.place ? 'added to' : 'added', place: added.place, like: added.did })
  // Only how an item ended up counts.
  const items = new Set<string>()
  const rest = lines.map((l) => l.did).filter((did) => {
    if (known.test(did)) return false
    const item = /^(?:un)?ticked (.*)$/s.exec(did)?.[1]
    return item === undefined || !items.has(item) && !!items.add(item)
  })
  for (const [words, say] of counted) {
    const these = rest.filter((did) => words.test(did))
    // Items and checklists are removed too, but those have been counted by then.
    for (const did of these) rest.splice(rest.indexOf(did), 1)
    if (these.length) facts.push({ text: say(these.length) || described(these), like: these[0]! })
  }
  for (const did of rest) facts.push({ text: did, like: did })
  const kinds: Kind[] = end ? [end.did.split(' ')[0] as Kind] : [...(moved ? ['moved' as const] : []), ...(added ? ['new' as const] : [])]
  if (!kinds.length) kinds.push(find(/^commented/) ? 'comments' : 'small')
  return { id, seq: Math.max(...lines.map((l) => l.seq)), title: first.title ?? '', code: first.code, gone: lines.some((l) => l.gone), at: first.at, actors: actorsOf(lines), facts, to, kinds, notes: notesOf(kinds[0]!, lines) }
}

/** One for each card, with the latest first, and what was done to the lists and the board. */
export function digest(lines: Line[]): { cards: Sum[]; board: Line[] } {
  const all = Map.groupBy(lines, (l) => l.card ?? ''), board = all.get('') ?? []
  all.delete('')
  return { cards: [...all].map(([id, l]) => sum(id, l)), board }
}

export interface Group { id: string; kind: Kind; text: string; place?: Place | undefined; cards: Sum[] }
const says: [Kind, (n: number) => string][] = [
  ['new', (n) => n_(n, 'new card')],
  ['restored', (n) => n_(n, 'card') + ' restored'],
  ['archived', (n) => n_(n, 'card') + ' archived'],
  ['deleted', (n) => n_(n, 'card') + ' deleted'],
  ['comments', (n) => n_(n, 'card') + ' with new comments'],
  ['small', (n) => n_(n, 'card') + ' with small edits'],
]
/** The cards by what happened. `lists` are the IDs of the lists from left to right: the furthest one comes first. */
export function byKind(cards: Sum[], lists: string[]): Group[] {
  const moved = [...Map.groupBy(cards.filter((c) => c.kinds.includes('moved')), (c) => c.to?.id || c.to?.name || '')]
    .map(([id, all]) => ({ id: 'moved ' + id, kind: 'moved' as const, text: n_(all.length, 'card') + ' moved to', place: all[0]!.to, cards: all }))
    .sort((a, b) => lists.indexOf(b.place?.id ?? '') - lists.indexOf(a.place?.id ?? ''))
  const others = says.map(([kind, say]) => { const all = cards.filter((c) => c.kinds.includes(kind)); return { id: kind, kind, text: say(all.length), cards: all } })
  return [...moved, ...others].filter((g) => g.cards.length)
}

/** What a time falls under. */
export function span(at: string, now = Date.now()) {
  const t = Date.parse(at), today = new Date(now).setHours(0, 0, 0, 0), before = new Date(today).setDate(new Date(today).getDate() - 1)
  return now - t < 3_600_000 ? 'Last hour' : t >= today ? 'Earlier today' : t >= before ? 'Yesterday' : 'Earlier'
}
