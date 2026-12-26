// The person's own face, at the right end of the bar, with their settings and a way to
// let somebody else in on the same device.
import { ArrowLeftRight, LogOut, Settings, UserRound } from 'lucide'
import { useRef, useState } from 'preact/hooks'
import { Menu } from './cardmenu'
import { anyKept, forget } from './drafts'
import { go } from './router'
import { run, session } from './store'
import { icon, Mug, question } from './ui'

const You = icon(UserRound), Cog = icon(Settings)
export const Switch = icon(ArrowLeftRight), Out = icon(LogOut)

async function leaveNow() {
  const ok = await run('DELETE', '/session')
  if (ok) { forget(); location.assign('/') }
  return ok
}
/** Asks first when this browser still has text that isn't saved. */
export async function leave() {
  if (!anyKept()) return leaveNow()
  const label = session.value.picks ? 'Switch person' : 'Sign out'
  question.value = { title: label + '?', text: 'This browser has descriptions or comments that aren’t saved. They will be lost.', label, wait: true, yes: leaveNow }
  return
}

export function Me() {
  const { person, picks } = session.value
  const [open, setOpen] = useState<{ keys: boolean } | null>(null), button = useRef<HTMLButtonElement>(null)
  const close = () => { setOpen(null); button.current?.focus() }
  const r = open && button.current!.getBoundingClientRect()
  // A phone has no room for the settings in its bar.
  const phone = matchMedia('(max-width: 680px)').matches
  return <>
    <button class="mine" ref={button} aria-label={`${person!.name}, you`} data-tip={person!.name} aria-haspopup="menu" aria-expanded={!!open} onClick={(e) => setOpen({ keys: !e.detail })}><Mug p={person!} class="s28" /></button>
    {r && <div class="veil" onClick={(e) => { if (e.target === e.currentTarget) close() }}>
      <Menu x={r.right - 232} other={r.right} y={r.bottom + 6} width={232} label="You" take={open.keys || 'menu'} close={close}>
        <div class="whoami"><Mug p={person!} class="s40" /><div><div class="strong">{person!.name}</div><div class="hint">{picks ? 'On this device' : 'Signed in'}</div></div></div>
        <button class="item" role="menuitem" data-apart onClick={() => { close(); go('/settings') }}>{phone ? <><Cog />Settings</> : <><You />Your settings</>}</button>
        <button class="item" role="menuitem" onClick={() => { close(); leave() }}>{picks ? <><Switch />Switch person</> : <><Out />Sign out</>}</button>
      </Menu>
    </div>}
  </>
}
