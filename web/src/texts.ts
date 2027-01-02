// Which cards of a board have some words. The board doesn't come with all of its texts, so the server is asked.
import { effect } from '@preact/signals'
import { get } from './api'
import { hits, parts, place } from './filters'
import { filter, listener, openBoard, until } from './store'

const asked = new Map<string, Promise<unknown>>()
/** Asks for the words, unless that was done already. */
export function need(board: string, words: string, again = false) {
  const key = place(board, words)
  if (!asked.has(key) || again) asked.set(key, until(async () => {
    const { cards } = await get<{ cards: string[] }>(`/boards/${board}/found?text=${encodeURIComponent(words)}`)
    hits.value = new Map(hits.peek()).set(key, new Set(cards))
  }))
  return asked.get(key)!
}
const text = () => filter.value.find((p) => p.startsWith('text='))
effect(() => { const b = openBoard.value, t = text(); if (b && t) need(b.id, parts(t)[1]) })

/** What changed can have other words now. The ones on screen are asked for again, and the others once somebody wants them. */
let late = 0
const stale = () => {
  clearTimeout(late)
  late = window.setTimeout(() => {
    const b = openBoard.peek(), t = text()
    asked.clear()
    if (b && t) need(b.id, parts(t)[1])
  }, 300)
}
const { event, missed } = listener
listener.event = (e) => { event(e); if (asked.size && e.boardId) stale() }
listener.missed = () => { missed(); stale() }
