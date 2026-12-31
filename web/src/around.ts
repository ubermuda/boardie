/** Where a card is among the others, without those that are gone. */
export function around(ids: string[], id: string, gone: (id: string) => boolean) {
  const all = ids.filter((x) => x === id || !gone(x)), at = all.indexOf(id)
  return { at, of: all.length, before: all[at - 1], after: all[at + 1] }
}
