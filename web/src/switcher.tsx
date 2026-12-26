// The bird in the bar. A click on it, or B, opens a menu to go to another board.
import { Bar } from './bar'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { LayoutGrid } from 'lucide'
import { newBoard } from './boards'
import { Menu } from './cardmenu'
import { drag } from './drag'
import { go, path } from './router'
import { boardPath, canEdit, loadBoard, loadBoards, shownBoards, watchBoards } from './store'
import { icon, Logo, Plus } from './ui'

const All = icon(LayoutGrid)

export function Switcher({ board }: { board: string | undefined }) {
  const [open, setOpen] = useState<{ keys: boolean } | null>(null)
  const bird = useRef<HTMLAnchorElement>(null), from = useRef<Element | null>(null)
  const show = (keys: boolean) => { from.current = keys ? document.activeElement : null; setOpen({ keys }) }
  // Known before the menu opens, so that it opens with the boards in it.
  useEffect(() => { loadBoards().catch(() => {}) }, [])
  useLayoutEffect(() => setOpen(null), [path.value])
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if (e.key.toLowerCase() !== 'b' || e.metaKey || e.ctrlKey || e.altKey || drag.peek() || /^(INPUT|TEXTAREA)$/.test((e.target as Element).tagName) || document.querySelector('dialog[open], [role=menu]:not([inert], [inert] *)')) return
      e.preventDefault(); show(true)
    }
    addEventListener('keydown', key)
    return () => removeEventListener('keydown', key)
  }, [])
  // Six quick taps on it. The menu opens and closes meanwhile, so they don't all reach the bird.
  useEffect(() => {
    let taps = 0, last = 0
    const tap = (e: MouseEvent) => {
      const on = document.elementsFromPoint(e.clientX, e.clientY).includes(bird.current!)
      taps = !on ? 0 : e.timeStamp - last < 600 ? taps + 1 : 1
      last = e.timeStamp
      if (taps < 6 || !document.querySelector('.lists') || matchMedia('(prefers-reduced-motion: reduce)').matches) return
      taps = 0
      e.preventDefault(); e.stopPropagation(); setOpen(null)
      // An iPhone only asks during a tap, so this can't wait for the download.
      const phone = globalThis.DeviceMotionEvent as { requestPermission?: () => Promise<string> } | undefined
      const motion = phone?.requestPermission?.() ?? Promise.resolve()
      import('./snow').then((m) => m.snow(motion), () => {})
    }
    addEventListener('click', tap, true)
    return () => removeEventListener('click', tap, true)
  }, [])
  return (
    <>
      {/* It is still a link, so that all boards can be opened in a new tab. */}
      <a class="home" href="/" ref={bird} role="button" aria-label="Boardie, switch boards" data-tip="Switch boards" aria-haspopup="menu" aria-expanded={!!open}
        onClick={(e) => { if (e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return; e.preventDefault(); show(!e.detail) }}
        onKeyDown={(e) => { if (e.key === ' ') { e.preventDefault(); show(true) } }}><Logo />{!board && 'Boardie'}</a>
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
    <div class="veil" onClick={(e) => { if (e.target === e.currentTarget) close() }}>
      <Menu x={r.left} y={r.bottom + 6} label="Boards" take={keys || 'menu'} close={close}>
        {all.length > 0 && <><div class="some">{all.map((b) => {
          const early = () => { loadBoard(b.id).catch(() => {}) }
          return <a key={b.id} class="item" role="menuitem" href={boardPath(b.id)} data-first={b.id === next ? '' : undefined} aria-current={b.id === board ? 'page' : undefined} onClick={leave} onPointerEnter={early} onFocus={early}><span class="dot" data-c={b.color} /><span class="cut">{b.name}</span></a>
        })}</div><hr /><Bar /></>}
        <button class="item" role="menuitem" onClick={() => { leave(); if (canEdit()) { newBoard.value = true; go('/') } }}><Plus />New board</button>
        <a class="item" role="menuitem" href="/" onClick={leave}><All />All boards</a>
      </Menu>
    </div>
  )
}
