// The person's own face, at the right end of the bar, with their settings and a way to
// let somebody else in on the same device.
import { ArrowLeftRight, LogOut, Snowflake } from 'lucide'
import { useRef, useState } from 'preact/hooks'
import { anyKept, forget } from './drafts'
import { run, session } from './store'
import { icon, later, Mug, question } from './ui'

const MeMenu = later(() => import('./rest').then((m) => m.MeMenu))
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
  const { person } = session.value
  const [open, setOpen] = useState<{ keys: boolean } | null>(null), button = useRef<HTMLButtonElement>(null)
  const close = () => { setOpen(null); button.current?.focus() }
  return <>
    <button class="mine" ref={button} aria-label={`${person!.name}, you`} data-tip={person!.name} aria-haspopup="menu" aria-expanded={!!open} aria-current={here} onPointerEnter={soon} onClick={(e) => { soon(); setOpen({ keys: !e.detail }) }}><Mug p={person!} class="s28" /></button>
    {open && <MeMenu at={button.current!} keys={open.keys} here={here} close={close} />}
  </>
}
