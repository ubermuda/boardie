// The bird in the bar. A click on it, or B, opens a menu to go to another board. Next to
// it, a page that isn't a board has the way back to the last one.
import { find, Look } from './app'
import { Bar } from './bar'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { signal } from '@preact/signals'
import { Archive, ArrowLeft, LayoutGrid, SquareUserRound } from 'lucide'
import { newBoard } from './boards'
import { Menu } from './cardmenu'
import { drag, dropped } from './drag'
import { isShortcut } from './keyboard'
import { Ordered } from './order'
import { go, path } from './router'
import { boardPath, canEdit, loadBoard, loadBoards, loadMine, shownBoards, shownMine, until, watchBoards } from './store'
import { Down, icon, Logo, Plus } from './ui'

const All = icon(LayoutGrid), Box = icon(Archive), Left = icon(ArrowLeft, 18), You = icon(SquareUserRound)

/** How many cards wait for the person. The ring is as wide as a short number, so that the link stays in its place. */
export const Waiting = () => { const all = shownMine.value, n = all?.cards.length; return !all ? <span class="n" style="background:none;padding:0 3px"><span class="mark" data-s="saving" style="margin:0" /></span> : n ? <> <span class="n">{n}{all.more && '+'}</span></> : null }

/** The last board that was open in this tab. */
const last = signal(sessionStorage.getItem('board'))
function Back() {
  useEffect(watchBoards, [])
  const all = shownBoards.value, b = all?.find((b) => b.id === last.value)
  // Nothing until the names are known, so that it doesn't change while it is read.
  return all && <a class="back" href={b ? boardPath(b.id) : '/'}><Left /><span class="cut">Back to {b ? b.name : 'your boards'}</span></a>
}

export function Switcher({ board, at }: { board: string | undefined; at: string }) {
  const away = at === 'settings' || at === 'archive' || at === 'for-you'
  const [open, setOpen] = useState<{ keys: boolean } | null>(null)
  const bird = useRef<HTMLAnchorElement>(null), from = useRef<Element | null>(null)
  const show = (keys: boolean) => { from.current = keys ? document.activeElement : null; setOpen({ keys }) }
  // Known before the menu opens, so that it opens with the boards in it.
  useEffect(() => { until(loadBoards); until(loadMine) }, [])
  useLayoutEffect(() => setOpen(null), [path.value])
  useLayoutEffect(() => { if (board) { last.value = board; try { sessionStorage.setItem('board', board) } catch { /* full, or not allowed */ } } }, [board])
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if (!isShortcut(e, 'b') || drag.peek()) return
      e.preventDefault(); show(true)
    }
    addEventListener('keydown', key)
    return () => removeEventListener('keydown', key)
  }, [])
  return (
    <>
      {/* It is still a link, so that all boards can be opened in a new tab. */}
      <a class="home" href="/" ref={bird} role="button" aria-label="Boardie, switch boards" data-tip="Switch boards" aria-haspopup="menu" aria-expanded={!!open}
        onClick={(e) => { if (e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return; e.preventDefault(); show(!e.detail) }}
        onKeyDown={(e) => { if (e.key === ' ') { e.preventDefault(); show(true) } }}><Logo /><Down /></a>
      {away ? <Back /> : !board && <div class="bm"><button class="bn" data-tip="Switch boards" aria-haspopup="menu" aria-expanded={!!open} onClick={(e) => show(!e.detail)}>Boardie</button></div>}
      {open && <Boards board={board} at={bird.current!} keys={open.keys} close={() => { setOpen(null); (from.current as HTMLElement | null)?.focus?.({ preventScroll: true }) }} leave={() => setOpen(null)} />}
    </>
  )
}

function Boards({ board, at, keys, close, leave }: { board: string | undefined; at: HTMLElement; keys: boolean; close: () => void; leave: () => void }) {
  const all = shownBoards.value ?? [], r = at.getBoundingClientRect()
  // B and then Enter goes to the next board, and from the last one to the first.
  const next = all[(all.findIndex((b) => b.id === board) + 1) % all.length]?.id
  useEffect(watchBoards, [])
  return (
    <div class="veil" onClick={(e) => { if (e.target === e.currentTarget && !dropped()) close() }}>
      <Menu x={r.left} y={r.bottom + 6} above={r.top - 6} label="Boards" take={keys || 'menu'} close={close}>
        {all.length > 0 && <><Ordered class="some" all={all}>{(b, at) => {
          const early = () => { loadBoard(b.id).catch(() => {}) }
          return <a key={b.id} {...at} class={'item' + at.class} draggable={false} role="menuitem" href={boardPath(b.id)} data-first={b.id === next ? '' : undefined} aria-current={b.id === board ? 'page' : undefined} onClick={(e) => { dropped() ? e.preventDefault() : leave() }} onPointerEnter={early} onFocus={early}><span class="dot" data-c={b.color} /><span class="cut">{b.name}</span></a>
        }}</Ordered><hr /><Bar /></>}
        <button class="item" role="menuitem" onClick={() => { leave(); if (canEdit()) { newBoard.value = true; go('/') } }}><Plus />New board</button>
        <button class="item pulls" role="menuitem" onClick={() => { leave(); find() }}><Look size={16} />Search</button>
        <a class="item" role="menuitem" href="/for-you" aria-current={path.value === '/for-you' ? 'page' : undefined} onClick={leave}><You />For you<Waiting /></a>
        <a class="item" role="menuitem" href="/" onClick={leave}><All />All boards</a>
        <a class="item" role="menuitem" href="/archive" aria-current={path.value === '/archive' ? 'page' : undefined} onClick={leave}><Box />Archive</a>
      </Menu>
    </div>
  )
}
