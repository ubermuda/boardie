// Labels of cards: bug, or milestone:beta with a value. A card has each name once, and all
// values of a name have its color. The server has the same rules in server/src/labels.zig.
import { signal } from '@preact/signals'
import type { Board, Card } from './types'

export type Color = Board['labels'][number]['color']
/** The color that the pointer is on, which every label of that name shows until it leaves. */
export const peek = signal<{ name: string; color: Color } | null>(null)
/** The name, and the value when there is one. */
export const split = (l: string): [name: string, value?: string] => { const i = l.indexOf(':'); return i < 0 ? [l] : [l.slice(0, i), l.slice(i + 1)] }
export const join = (name: string, value?: string) => value === undefined ? name : name + ':' + value
/** By name, whatever the capitals. */
export const sorted = (all: string[]) => all.sort((x, y) => x.toLowerCase() < y.toLowerCase() ? -1 : 1)
export const colorOf = (b: Board, l: string): Color => {
  const [name] = split(l), p = peek.value
  return p?.name === name ? p.color : b.labels.find((x) => x.name === name)?.color ?? 'gray'
}
export interface Relabel { name: string; newName: string; value?: string | undefined; newValue?: string | undefined }
/** A label once it has another name, or one of its values does. */
export const relabel = (l: string, { name, newName, value, newValue }: Relabel) => { const [n, v] = split(l); return n === name ? join(newName, v !== undefined && v === value ? newValue : v) : l }
export const relabeled = (c: Card, to: Relabel): Card => !c.labels?.some((l) => split(l)[0] === to.name) ? c : { ...c, labels: sorted(c.labels.map((l) => relabel(l, to))) }
