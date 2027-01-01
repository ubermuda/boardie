// Our own dropdown: a button with what is chosen, that opens a menu with the rest.
import type { ComponentChildren, FunctionComponent } from 'preact'
import { useRef, useState } from 'preact/hooks'
import { Menu } from './cardmenu'
import { Down, focus, type Svg } from './ui'

/** `label` is for screen readers. `mark` takes the place of the arrow while there is one. With `plain` it is part of a line of text. */
export function Choose({ label, value, options, pick, take, mark, plain, say, keys, panel }: { label: string; value: string; options: { id: string; name: string; /** The color of a list. */ dot?: string; icon?: FunctionComponent<Svg>; face?: ComponentChildren; /** What it means, only in the menu. */ text?: string; /** With a line above it. */ apart?: boolean }[]; pick: (id: string) => void; take?: boolean; mark?: ComponentChildren; plain?: boolean; /** What the button shows, instead of the name and an arrow. */ say?: ComponentChildren; /** Its shortcut, from `numbered`. */ keys?: object; /** What opens instead of a menu. The button then says more in its tooltip. */ panel?: (close: () => void) => ComponentChildren }) {
  const [open, setOpen] = useState<{ keys: boolean } | null>(null)
  const box = useRef<HTMLDivElement>(null), button = useRef<HTMLButtonElement | null>(null), now = options.find((o) => o.id === value)
  const close = () => { setOpen(null); button.current?.focus({ preventScroll: true }) }
  const face = (o: typeof now) => <>{o?.dot !== undefined && <span class="dot" data-lc={o.dot} />}{o?.icon && <o.icon />}{o?.face}<span class="cut">{o?.name}</span></>
  // Not of the button, which is a bit smaller while it is pressed.
  const r = open && box.current!.getBoundingClientRect()
  return (
    <div class={plain ? 'choose plain' : 'choose'} ref={box}>
      <button type="button" {...keys} class={plain ? 'link soft' : 'btn sec'} data-tip={say && !panel ? undefined : now?.name} aria-label={`${label}, ${now?.name ?? ''}`} aria-haspopup={panel ? 'dialog' : 'menu'} aria-expanded={!!open} ref={(el) => { button.current = el; if (take) focus(el) }}
        onClick={(e) => setOpen({ keys: !e.detail })}
        onKeyDown={(e) => { if (e.key === 'ArrowDown' || e.key === 'ArrowUp') { e.preventDefault(); setOpen({ keys: true }) } }}>{say ?? face(now)}{mark}{!say && <Down />}</button>
      {r && <div class="veil" onClick={(e) => { if (e.target === e.currentTarget) close() }}>
        <Menu x={r.left} y={r.bottom + 6} above={r.top - 6} width={r.width} label={label} take={open.keys || 'menu'} dialog={!!panel} close={close}>
          {panel ? panel(close) : options.map((o) => <button key={o.id} type="button" class="item" role="menuitemradio" aria-checked={o.id === value} data-first={o.id === value ? '' : undefined} data-apart={o.apart} onClick={() => { close(); if (o.id !== value) pick(o.id) }}>{o.text ? <>{o.icon && <o.icon />}<span><span class="strong">{o.name}</span><span class="hint">{o.text}</span></span></> : face(o)}</button>)}
        </Menu>
      </div>}
    </div>
  )
}
