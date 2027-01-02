// What is typed in search: label:, assignee:, due:, and board:, and anything else is words. search.tsx shows it.
import type { Pick } from './filters'

/** The operators, and the kind of filter that each of them makes. */
export const ops = { label: 'label', assignee: 'person', due: 'due', board: 'board' } as const
export type Op = keyof typeof ops
/** What can follow an operator, with all its names. `also` are shorter names, which count when nothing has the whole one. */
export interface Value { p: Pick; names: string[]; also?: string[] | undefined }
export type Values = Record<Op, Value[]>
/** The operator that is still being typed, with what follows it so far and what that already means. */
export interface Live { op: Op; short: boolean; text: string; at: number; picks: Pick[] }
export interface Typed { picks: Pick[]; odd: [Op, string][]; live?: Live | undefined; /** Without what became a pick. */ left: string; words: string }

const low = (s: string) => s.toLowerCase()
const tidy = (s: string) => s.trim().replace(/\s+/g, ' ')
/** All that are called exactly that. Without any, all whose first name is that. */
function means(all: Value[], text: string, short: boolean) {
  const t = low(text), by = (how: (v: Value) => boolean | undefined) => all.filter(how).map((v) => v.p)
  if (!t) return []
  // @me is short for assignee:@me. Somebody can be called me.
  const whole = by((v) => v.names.some((n) => low(n) === (short && t === 'me' ? '@me' : t)))
  return whole.length ? whole : by((v) => v.also?.some((n) => low(n) === t))
}

export function read(q: string, values: Values): Typed {
  const out: Typed = { picks: [], odd: [], live: undefined, left: '', words: '' }, starts = [...q.matchAll(/(^|\s)(label:|assignee:|due:|board:|@)/gi)]
  let done = 0, words = ''
  starts.forEach((m, i) => {
    const at = m.index + m[1]!.length, from = at + m[2]!.length
    if (at < done) return // in quotes
    const short = m[2] === '@', op = short ? 'assignee' : low(m[2]!.slice(0, -1)) as Op, all = values[op]
    out.left += q.slice(done, at); words += q.slice(done, at)
    const quoted = /^"([^"]*)"?/.exec(q.slice(from)), rest = q.slice(from, starts[i + 1]?.index), first = /^\S*/.exec(rest)![0], t = low(rest).trimStart()
    const end = (n: number) => { done = from + n }
    const live = (text: string, n: number) => { out.live = { op, short, text, at, picks: means(all, text, short) }; out.left += q.slice(at, from + n); end(n) }
    const take = (text: string, n: number) => { const p = means(all, text, short); if (p.length) out.picks.push(...p); else { if (text) out.odd.push([op, text]); out.left += q.slice(at, from + n) } end(n) }
    if (quoted) {
      const n = quoted[0].length
      return !/"$/.test(quoted[0].slice(1)) && from + n === q.length ? live(quoted[1]!, n) : take(quoted[1]!, n)
    }
    // A name can have spaces, so it goes on for as long as something is called like that.
    if (from + rest.length === q.length && (first === rest || t && rest === rest.trimStart() && all.some((v) => v.names.some((x) => low(x).startsWith(t))))) return live(rest.trimEnd() === first ? first : rest, rest.length)
    for (let to = rest.trimEnd().length; to > first.length; to = rest.slice(0, to).search(/\s+\S*$/)) if (all.some((v) => v.names.some((x) => low(x) === low(tidy(rest.slice(0, to)))))) return take(tidy(rest.slice(0, to)), to)
    take(first, first.length)
  })
  out.left = (out.left + q.slice(done)).trimStart()
  out.words = tidy(words + q.slice(done))
  return out
}

/** The operator that the last word starts, such as label for la. */
export function begins(q: string): Op | undefined {
  const t = /(?:^|\s)([a-z]+)$/i.exec(q)?.[1]!.toLowerCase()
  return t ? (Object.keys(ops) as Op[]).find((o) => o.startsWith(t)) : undefined
}
/** What is typed once an operator is taken: in place of the one that is being typed, or of its beginning. */
export function withOp(q: string, o: Op, live?: Live) {
  const left = q.slice(0, live ? live.at : begins(q) === o ? q.search(/[a-z]+$/i) : undefined)
  return left + (left && !/\s$/.test(left) ? ' ' : '') + o + ':'
}
