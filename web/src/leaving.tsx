// The end of the settings about yourself: a copy of your data, and deleting your account.
import { Trash2 } from 'lucide'
import { useEffect, useRef, useState } from 'preact/hooks'
import { call, get } from './api'
import { Choose } from './choose'
import { forget } from './drafts'
import { Box, Password, Tick, useForm, Vouch } from './settings'
import { session } from './store'
import type { Leaving } from './types'
import { icon, list, Opener, saving, Wait } from './ui'

const Bin = icon(Trash2)
export const Download = ({ all }: { all?: boolean }) => <a class="btn sm sec" data-plain download href="/api/v1/me/export">Download{all && ' your data'}</a>

export function Farewell() {
  const { person, teams } = session.value, [open, setOpen] = useState(false), button = useRef<HTMLButtonElement>(null)
  return <>
    <div class="row"><div class="mid"><h3>Your data</h3><p class="hint">Every board you can see, with its cards, comments, and files, in one zip.</p></div><Download /></div>
    {/* Without its owner, an install for one team couldn't be used any more. */}
    {(teams || !person!.owner) && <>
      <div class="row split"><div class="mid"><h3>Delete your account</h3><p class="hint">For good, with the boards that only you are on.</p></div><Opener open={open} class="sm sec bad" icon={Bin} button={button} onClick={() => setOpen(!open)}>Delete</Opener></div>
      {open && <Delete close={() => { setOpen(false); button.current?.focus() }} />}
    </>}
  </>
}

export function Delete({ close }: { close: () => void }) {
  const { hasPassword, trusted } = session.value.person!, [is, set] = useState<Leaving | null>(null), [password, setPassword] = useState(''), [forgetName, setForget] = useState(false), [admins, setAdmins] = useState<Record<string, string>>({})
  const { send, busy, setError, alert } = useForm()
  useEffect(() => { get<Leaving>('/me/leaving').then(set, () => setError('This couldn’t be loaded. Close it and try again.')) }, [])
  if (!trusted) return <Box close={close}><Vouch /></Box>
  if (!is) return <Box close={close}>{alert || <Wait />}</Box>
  const { deleted, passed, invited } = is, stays = is.stay + passed.length > 0
  const go = async (e: Event) => {
    e.preventDefault()
    if (await send(() => call('POST', '/me/delete', { password, forgetName, admins }))) { forget(); location.assign('/') }
  }
  return (
    <Box close={close}>
      <div class="md"><ul>
        <li>Your {hasPassword && 'email address, password, '}picture, agents, and scripts are deleted right away. There is no way back.</li>
        {deleted.length > 0 && <li>{deleted.length > 1 ? 'These boards are' : 'This board is'} deleted, because nobody else is on {deleted.length > 1 ? 'them' : 'it'}: <strong>{list(deleted)}</strong>.</li>}
        {passed.map(({ id, board, to }) => <li key={id}>{to[1] ? <>New admin of <strong>{board}</strong>: <Choose plain label={`New admin of ${board}`} value={admins[id] ?? to[0]!.id} options={to} pick={(p) => setAdmins({ ...admins, [id]: p })} /></> : <>{to[0]!.name} becomes an admin of <strong>{board}</strong>.</>}</li>)}
        {stays && <li>What you wrote on the boards of others stays there.</li>}
        {invited.length > 0 && <li>{list(invited)} can’t come in with your link any more.</li>}
      </ul></div>
      <form class="stack" onSubmit={go}>
        {stays && <Tick on={forgetName} set={setForget} label="Take my name off what stays" hint="It says “Someone who left” instead." />}
        {hasPassword && <><input type="text" autocomplete="username" hidden /><Password value={password} set={setPassword} first /></>}
        {alert}
        <div class="acts wraps"><button class="btn danger" type="submit" {...saving(busy)}>Delete your account</button><Download all /></div>
      </form>
    </Box>
  )
}
