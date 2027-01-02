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

/** Boards are in rows, so one takes the place of the nearest. Styles move them until it is dropped. A board with
 *  views is taller: one goes past it only once the pointer is where it would be then, or the two would keep trading places. */
arrange.where = (box, x, y) => {
  const own = box.querySelector(':scope > .void'), mine = own && place(own)
  let index = 0, gap = Infinity
  for (const [i, el] of [...box.querySelectorAll<HTMLElement>(':scope > [data-board]')].entries()) {
    const r = place(el), g = Math.hypot(Math.max(r.left - x, 0, x - r.right), Math.max(r.top - y, 0, y - r.bottom))
    if (g < gap) { gap = g; index = mine && el !== own && (mine.top < r.top ? y < r.bottom - mine.height : y > r.top + mine.height) ? +(own as HTMLElement).style.order : +(el.style.order || i) }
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
