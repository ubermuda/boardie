// Saving and changing the views of a board, and what happens to the one that is open. What a view
// filters by is in filters.ts, and filter.tsx has the menus.
import { batch, effect } from '@preact/signals'
import { newId } from './actions'
import { call } from './api'
import { arrange } from './drag'
import { type Pick, picksOf, same, viewOf } from './filters'
import { go, inView, own } from './router'
import { boardPath, canEdit, change, filter, openBoard, openView, shownBoard, type Edit } from './store'
import { toast } from './toast'
import type { View } from './types'

/** All of them are saved on their board, so a change shows the board with another list of them. */
const save = (board: string, what: string, views: View[], send: Parameters<typeof change>[2], ...rest: Edit[]) => change(what, [{ kind: 'board', id: board, set: { views } }, ...rest], send)
const of = (board: string) => shownBoard(board).peek()!.board.views
const at = (board: string, v?: View) => `/boards/${board}/views${v ? '/' + v.id : ''}`
/** What the address has on top of a view goes once the view has that itself. */
const tidy = () => { const v = openView.peek(); if (v && own.peek() && same(own.peek()!, picksOf(v))) own.value = undefined }

/** Another view has that name already, whatever the capitals. */
export const taken = (board: string, name: string, but?: string) => { const v = of(board).find((v) => v.id !== but && v.name.toLowerCase() === name.trim().replace(/\s+/g, ' ').toLowerCase()); return v ? `This board already has a view “${v.name}”.` : '' }

const making = new Set<string>()
/** Saves what the board is filtered by as a new view, and opens it. */
export function createView(name: string) {
  if (!canEdit()) return
  const b = openBoard.peek()!, id = newId(), by = viewOf(filter.peek())
  making.add(id)
  batch(() => {
    save(b.id, 'The view', [...b.views, { id, name, slug: '', ...by }], () => call('POST', at(b.id), { id, name, ...by }), { kind: 'view', id, make: {} }).then((ok) => { if (ok) tidy(); making.delete(id) })
    inView.value = id
  })
}
/** Saves the filter in the view that is open. */
export function saveView() {
  const b = openBoard.peek()!.id, v = openView.peek()!, by = viewOf(filter.peek())
  save(b, 'The view', of(b).map((x) => x.id === v.id ? { ...x, ...by } : x), () => call('PATCH', at(b, v), by)).then((ok) => { if (ok) tidy() })
}
export const renameView = (board: string, v: View, name: string) => save(board, 'The new name', of(board).map((x) => x.id === v.id ? { ...x, name } : x), () => call('PATCH', at(board, v), { name }))
export function deleteView(board: string, v: View) {
  if (!canEdit()) return
  go(boardPath(board))
  save(board, 'The view', of(board).filter((x) => x.id !== v.id), () => call('DELETE', at(board, v)), { kind: 'view', id: v.id, gone: true })
}
/** They have the same order for everyone on the board. */
arrange.view = (board, id, index) => {
  const all = of(board), v = all.find((x) => x.id === id), order = all.filter((x) => x !== v)
  if (!v || all[index] === v) return
  order.splice(index, 0, v)
  save(board, 'The new place of the view', order, () => call('PATCH', at(board, v), index ? { after: order[index - 1]!.id } : { first: true }))
}

// The view that is open can be deleted by somebody else. Then its filter stays, as one without a view.
let last: { id: string; picks: Pick[] } | undefined
effect(() => {
  const id = inView.value, v = openView.value, b = openBoard.value
  if (v) { last = { id: v.id, picks: picksOf(v) }; inView.value = v.id }
  else if (id && b) batch(() => {
    const was = last?.id === id
    if (was) own.value = own.peek() ?? last!.picks
    inView.value = undefined
    if (!making.has(id)) toast(was ? 'This view was deleted. Its filter stays until you clear it.' : 'This view doesn’t exist', 'deleted')
  })
})
