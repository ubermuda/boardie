// Only for a hosted beta, see ADR-023: where the links in the emails of the waiting list lead.
import type { ComponentChildren } from 'preact'
import { useEffect, useState } from 'preact/hooks'
import { call } from './api'
import { linked, useForm } from './settings'
import { Act, Wait } from './ui'

export function Waiting({ children: bird }: { children: ComponentChildren }) {
  const [link] = useState(linked), leaves = location.pathname.endsWith('/leave'), [done, setDone] = useState(false), { send, alert } = useForm()
  const go = () => send(async () => { await call('POST', leaves ? '/waiting/leave' : '/waiting/confirm', link); setDone(true); return true })
  useEffect(() => { if (!leaves) go() }, [])
  const says = (title: string, text: ComponentChildren) => <div><h1>{title}</h1><p class="hint big">{text}</p></div>
  if (done) return <section>{bird}{leaves ? says('You’re off the list', 'Your email address is deleted. You can close this page.') : says('You’re on the waiting list', <>We’ll email <strong>{link.email}</strong> when there is a spot for you. You can close this page.</>)}</section>
  if (!leaves) return alert ? <section>{bird}<h1>That didn’t work</h1>{alert}</section> : <Wait />
  return <section>{bird}{says('Leave the waiting list?', <>We delete <strong>{link.email}</strong>, and won’t email you about a spot.</>)}{alert}<Act class="btn" act={go}>Take me off the list</Act></section>
}
