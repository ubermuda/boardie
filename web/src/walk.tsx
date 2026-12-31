// Going from an open card to the next or previous one, of its list or of For you.
import { ChevronDown, ChevronUp } from 'lucide'
import { signal } from '@preact/signals'
import { useEffect, useLayoutEffect } from 'preact/hooks'
import { around } from './around'
import { isShortcut } from './keyboard'
import { path, rename, setWalk, walk } from './router'
import { boardOf, cardPath, loadBoard, loadCard, shownBoard, shownCard, until } from './store'
import { icon } from './ui'

const Up = icon(ChevronUp, 20), Down = icon(ChevronDown, 20)

/** The card that somebody went on to, for the page that it leads back to, and which way it was: 1 is the next one, 0 another way to open it. */
export const last = { path: '', way: 0 }
/** Those that turned out to be deleted, or not shared any more. */
const missing = signal<string[]>([])
/** How the last step was made: with the keyboard on one of the buttons, the focus stays there. */
let on = 0, stepped = false

export function Neighbors({ id, board }: { id: string; board: string }) {
  const w = walk.value, b = shownBoard(board).value, has = !!w?.ids.includes(id)
  // Opened from its list, or from a link. Older cards that are hidden there are left out.
  useEffect(() => {
    if (has || !b) return
    const list = b.lists.find((l) => b.cards.get(l.id)!.some((c) => c.id === id))
    if (list) setWalk({ ids: b.cards.get(list.id)!.filter((c) => c.id === id || b.seen.get(list.id)!.includes(c)).map((c) => c.id), list: list.name })
  }, [has, b])
  const { at, of, before, after } = around(has ? w!.ids : [id], id, (x) => missing.value.includes(x) || !!shownCard(x).value?.card.archivedAt)
  // Both are loaded already, with their boards, so that they show at once.
  useEffect(() => { for (const x of [before, after]) if (x) until(() => loadCard(x)).then((ok) => { if (ok) loadBoard(boardOf(x)!).catch(() => {}); else missing.value = [...missing.value, x] }) }, [before, after])
  const step = (to: string | undefined, by = 0) => {
    if (!to) return
    const from = path.peek(), show = () => {
      if (path.peek() !== from) return
      on = by; stepped = true
      last.way = to === after ? 1 : -1
      rename(cardPath(to))
      if (!w!.list) last.path = path.peek()
    }
    boardOf(to) ? show() : until(() => loadCard(to)).then((ok) => { if (ok) show() })
  }
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      const to = isShortcut(e, 'j', 1) ? after : isShortcut(e, 'k', 1) ? before : undefined
      if (to) { e.preventDefault(); step(to) }
    }
    addEventListener('keydown', key)
    return () => removeEventListener('keydown', key)
  }, [before, after])
  // The list behind comes along, and has the focus there once the card closes.
  useLayoutEffect(() => {
    const there = () => document.querySelector<HTMLElement>(`[data-card="${id}"]`), came = stepped
    on = 0; stepped = false
    if (came) {
      there()?.scrollIntoView({ block: 'nearest', inline: 'nearest' })
      // It looks like the same window, so it doesn't fade in again. It only opens after this.
      queueMicrotask(() => { for (const a of document.querySelector('.over')?.getAnimations({ subtree: true }) ?? []) if ('animationName' in a && /^(fade|rise)$/.test(a.animationName as string)) a.finish() })
    }
    else last.way = 0
    return () => { if (came) there()?.focus({ preventScroll: true }) }
  }, [])
  if (of < 2) return null
  const button = (Icon: typeof Up, says: string, to: string | undefined, by: number, key: string) => {
    const title = to && (shownCard(to).value?.card.title ?? b?.cards.get(b.lists.find((l) => b.cards.get(l.id)!.some((c) => c.id === to))?.id ?? '')?.find((c) => c.id === to)?.title)
    return <button class="ico" disabled={!to} data-met={to && on === by ? 'y' : undefined} aria-label={`${says} card`} aria-keyshortcuts={key} data-tip={title && `${says}: ${title}`} onClick={(e) => step(to, e.detail ? 0 : by)}><Icon /></button>
  }
  return <div class="nx"><span class="cut">{at + 1} of {of} {w!.list ? `in ${w!.list}` : 'for you'}</span>{button(Up, 'Previous', before, -1, 'K')}{button(Down, 'Next', after, 1, 'J')}</div>
}
