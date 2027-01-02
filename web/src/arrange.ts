// Where a board goes that is dragged, or moved with Shift and the arrow keys. See order.tsx.
import { change, canEdit, shownBoards, type Edit } from './store'
import { call } from './api'
import { arrange, drag, place } from './drag'

/** Puts a board at an index among the others. Only the person sees that, in the same order everywhere. */
arrange.move = (id, index) => {
  const all = shownBoards.peek() ?? [], b = all.find((b) => b.id === id), order = all.filter((x) => x !== b)
  if (!b || all[index] === b) return
  order.splice(index, 0, b)
  const edits = order.map((x, i): Edit => ({ kind: 'board', id: x.id, set: { place: i + 1 } }))
  change('The new place of the board', [edits[index]!, ...edits.toSpliced(index, 1)], () => call('POST', `/boards/${id}/move`, index ? { after: order[index - 1]!.id } : { first: true }))
}

/** In a menu there is one in each row, and a board with views is taller. So what is held goes past another once its edge is
 *  over the middle of that one. Elsewhere it takes the place of the nearest, but only once the pointer is where it would be
 *  then. Otherwise a large one and a small one would keep trading places. Styles move them until it is dropped. */
arrange.where = (box, x, y, top) => {
  const own = box.querySelector<HTMLElement>(':scope > .void'), mine = own && place(own)
  const all = [...box.querySelectorAll<HTMLElement>(':scope > [data-board]')].map((el, i) => ({ el, r: place(el), at: +(el.style.order || i) })), was = all.find((a) => a.el === own)?.at ?? 0
  let index = was, gap = Infinity
  if (mine && all.every((a) => a.r.left === mine.left)) {
    for (const { el, r, at } of all) if (el !== own) {
      const middle = r.top + r.height / 2
      if (at > was && top + mine.height > middle) index = Math.max(index, at)
      if (at < was && top < middle) index = Math.min(index, at)
    }
    return { index }
  }
  for (const { el, r, at } of all) {
    const g = Math.hypot(Math.max(r.left - x, 0, x - r.right), Math.max(r.top - y, 0, y - r.bottom)), side = mine && mine.top === r.top
    if (g < gap) { gap = g; index = mine && el !== own && side && (at > was ? x < r.right - mine.width : x > r.left + mine.width) ? was : at }
  }
  return { index }
}

/** Gives back what to tell a screen reader. */
arrange.key = (e, all, move = arrange.move!) => {
  const el = (e.target as Element).closest<HTMLElement>('[data-board]'), i = all.findIndex((b) => b.id === el?.dataset.board)
  if (!e.shiftKey && !(e.target as Element).matches('.grip') || !e.key.startsWith('Arrow') || i < 0 || drag.peek()) return
  e.preventDefault(); e.stopPropagation()
  // In a menu there is one in each row, so there is no left or right.
  const each = [...el!.parentElement!.children] as HTMLElement[], wide = each.filter((x) => x.offsetTop === each[0]!.offsetTop).length, side = wide > 1 ? 1 : 0
  const to = i + ({ ArrowUp: -wide, ArrowDown: wide, ArrowLeft: -side, ArrowRight: side }[e.key] ?? 0)
  if (to === i || !all[to] || !canEdit()) return
  move(all[i]!.id, to)
  return `${all[i]!.name}, ${to + 1} of ${all.length}`
}
