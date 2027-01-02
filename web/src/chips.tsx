// How a part of a filter looks, in the line of a board, in its menu, and in search.
import { ListFilter, Search, SquareUserRound, UserRoundX, X } from 'lucide'
import { later, today, written } from './due'
import { parts, type Pick } from './filters'
import type { Color } from './labels'
import { mine, session } from './store'
import type { ActorRef, BoardSummary } from './types'
import { By, Day, icon, Label, nameOf } from './ui'

const Off = icon(X, 14, 2), Nobody = icon(UserRoundX, 18)
export const Glass = icon(Search), Me = icon(SquareUserRound, 18), New = icon(ListFilter)

/** What is known about the things that a filter names. */
export interface Known { who: Map<string, ActorRef>; color: (label: string) => Color; /** How many days ahead is soon. Left out when boards differ. */ soon?: number | undefined; boards?: BoardSummary[] | undefined }

export const kind = (p: Pick) => parts(p)[0]
export function words(p: Pick, { who, boards }: Known) {
  const [k, v] = parts(p), a = who.get(v)
  return k === 'label' ? v.replace(':', ' ') : k === 'due' ? v === 'late' ? 'Late' : 'Soon' : k === 'text' ? `“${v}”` : k === 'board' ? boards?.find((b) => b.id === v)?.name ?? '' : v === 'nobody' ? 'Nobody' : v === 'me' ? 'Me' : a ? mine(a) ? a.name : nameOf(a) : 'Somebody else'
}
/** What a pick means right now, where that changes by itself. Its word has a dashed line then. */
export const means = (p: Pick, { soon }: Known) => p === 'person=me' ? 'whoever is looking' : p === 'due=late' ? 'before today' : p === 'due=soon' ? soon === undefined ? 'as each board says' : 'until ' + written(later(today.value, soon), { month: 'short', day: 'numeric' }) : ''
export const tip = (p: Pick, k: Known) => p === 'person=me' ? 'Whoever is looking, now ' + session.value.person?.name : means(p, k) ? 'Now ' + means(p, k) : undefined
export function Chip({ p, known, off }: { p: Pick; known: Known; off?: boolean }) {
  const [k, v] = parts(p), a = known.who.get(v), x = off && <Off />
  return k === 'label' ? <span class="lb" data-h={known.color(v)}><Label l={v} bare />{x}</span>
    : <span class={'lb pl ' + (k === 'due' ? v : k)}>{k === 'due' ? <Day /> : k === 'text' ? <Glass /> : k === 'board' ? <span class="dot" data-c={known.boards?.find((b) => b.id === v)?.color} /> : v === 'me' ? <Me /> : a ? <By a={a} /> : <Nobody />}<span class={means(p, known) ? 'v dyn' : 'v'}>{words(p, known)}</span>{x}</span>
}
/** Neighbors of a kind, which a card needs one of. With `both`, it needs every label. */
export function groups(all: Pick[], both: boolean) {
  const out: Pick[][] = []
  for (const p of all) if (p !== 'labels=all') { const g = out.at(-1); if (g && kind(g[0]!) === kind(p) && !(both && kind(p) === 'label')) g.push(p); else out.push([p]) }
  return out
}
