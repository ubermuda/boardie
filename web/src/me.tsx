// The person's own face, at the right end of the bar, with their settings and a way to
// let somebody else in on the same device.
import { ArrowLeftRight, LogOut, Snowflake } from 'lucide'
import { useRef, useState } from 'preact/hooks'
import { Menu } from './cardmenu'
import { anyKept, forget } from './drafts'
import { season, seasonal, snowing, toggleSnow } from './seasons'
import { run, session } from './store'
import { phone } from './theme'
import { Cog, icon, Mug, question } from './ui'

const calm = matchMedia('(prefers-reduced-motion: reduce)')
export const Switch = icon(ArrowLeftRight), Out = icon(LogOut), Flake = icon(Snowflake)

async function leaveNow() {
  const ok = await run('DELETE', '/session')
  if (ok) { forget(); location.assign('/') }
  return ok
}
/** Asks first when this browser still has text that isn't saved. */
export async function leave() {
  if (!anyKept()) return leaveNow()
  const label = session.value.picks ? 'Switch person' : 'Sign out'
  question.value = { title: label + '?', text: 'This browser has text that isn’t saved. It will be lost.', label, wait: true, yes: leaveNow }
  return
}

/** `here` says that the settings are open, and `soon` gets them before the click. */
export function Me({ here, soon }: { here: 'page' | undefined; soon: () => void }) {
  const { person, picks } = session.value
  const [open, setOpen] = useState<{ keys: boolean } | null>(null), button = useRef<HTMLButtonElement>(null)
  const close = () => { setOpen(null); button.current?.focus() }
  const r = open && button.current!.getBoundingClientRect()
  return <>
    <button class="mine" ref={button} aria-label={`${person!.name}, you`} data-tip={person!.name} aria-haspopup="menu" aria-expanded={!!open} aria-current={here} onPointerEnter={soon} onClick={(e) => setOpen({ keys: !e.detail })}><Mug p={person!} class="s28" /></button>
    {r && <div class="veil" onClick={(e) => { if (e.target === e.currentTarget) close() }}>
      <Menu x={r.right - 232} other={r.right} y={r.bottom + 6} above={r.top - 6} width={232} label="You" take={open.keys || 'menu'} close={close}>
        <div class="whoami"><Mug p={person!} class="s40" /><div><div class="strong">{person!.name}</div><div class="hint">{picks ? 'On this device' : 'Signed in'}</div></div></div>
        <a class="item" role="menuitem" data-apart href="/settings" aria-current={here} onClick={close}><Cog />Settings</a>
        {/* The bar of a phone has no room for it. The menu stays open, to show that it is on. */}
        {phone.matches && seasonal.value && !season() && !calm.matches && <button class="item" role="menuitemcheckbox" aria-checked={snowing.value} onClick={toggleSnow}><Flake />Snow<span class="switch"><span /></span></button>}
        <button class="item" role="menuitem" onClick={() => { close(); leave() }}>{picks ? <><Switch />Switch person</> : <><Out />Sign out</>}</button>
      </Menu>
    </div>}
  </>
}
