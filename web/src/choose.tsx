// Our own dropdown: a button with what is chosen, that opens a menu with the rest.
import type { ComponentChildren } from 'preact'
import { useRef, useState } from 'preact/hooks'
import { Menu } from './cardmenu'
import { Down, focus } from './ui'

/** `label` is for screen readers. `mark` takes the place of the arrow while there is one. */
export function Choose({ label, value, options, pick, take, mark }: { label: string; value: string; options: { id: string; name: string; /** The color of a list. */ dot?: string }[]; pick: (id: string) => void; take?: boolean; mark?: ComponentChildren }) {
  const [open, setOpen] = useState<{ keys: boolean } | null>(null)
  const box = useRef<HTMLDivElement>(null), button = useRef<HTMLButtonElement | null>(null), now = options.find((o) => o.id === value)
  const close = () => { setOpen(null); button.current?.focus({ preventScroll: true }) }
  const face = (o: typeof now) => <>{o?.dot !== undefined && <span class="dot" data-lc={o.dot} />}<span class="cut">{o?.name}</span></>
  // Not of the button, which is a bit smaller while it is pressed.
  const r = open && box.current!.getBoundingClientRect()
  return (
    <div class="choose" ref={box}>
      <button type="button" class="btn sec" data-tip={now?.name} aria-label={`${label}, ${now?.name ?? ''}`} aria-haspopup="menu" aria-expanded={!!open} ref={(el) => { button.current = el; if (take) focus(el) }}
        onClick={(e) => setOpen({ keys: !e.detail })}
        onKeyDown={(e) => { if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); setOpen({ keys: true }) } }}>{face(now)}{mark}<Down /></button>
      {r && <div class="veil" onClick={(e) => { if (e.target === e.currentTarget) close() }}>
        <Menu x={r.left} y={r.bottom + 6} above={r.top - 6} width={r.width} label={label} take={open.keys || 'menu'} close={close}>
          {options.map((o) => <button key={o.id} type="button" class="item" role="menuitemradio" aria-checked={o.id === value} data-first={o.id === value ? '' : undefined} onClick={() => { close(); if (o.id !== value) pick(o.id) }}>{face(o)}</button>)}
        </Menu>
      </div>}
    </div>
  )
}
