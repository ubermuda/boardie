// Who is on a board, and what they can do there. An admin of the board can change it.
import { Eye, LogOut, Pencil, ShieldCheck, UserMinus } from 'lucide'
import { useEffect, useRef, useState } from 'preact/hooks'
import { canInvite } from './beta'
import { Menu } from './cardmenu'
import { Choose } from './choose'
import { go } from './router'
import { loadPeople, problem, run, session, shownBoard, shownPeople } from './store'
import type { Role } from './types'
import { Act, Close, Dialog, icon, Mug, Opener, question, State, Join, later } from './ui'

const roles = [
  { id: 'read', name: 'Read-only', text: 'See everything, change nothing', icon: icon(Eye) },
  { id: 'write', name: 'Read and write', text: 'Add, change, and delete cards and lists', icon: icon(Pencil) },
  { id: 'admin', name: 'Admin', text: 'Also share, rename, archive, and delete the board', icon: icon(ShieldCheck) },
]
const off = { id: '', name: 'Remove from board', text: 'They don’t see it any more', icon: icon(UserMinus), apart: true }
const out = { ...off, name: 'Leave this board', text: 'You don’t see it any more', icon: icon(LogOut) }

// The part with the settings has it, for *People*.
const Inviting = later(() => import('./pages').then((m) => m.Inviting))

export function Share({ id, close }: { id: string; close: () => void }) {
  const b = shownBoard(id).value, all = shownPeople.value, me = session.value.person!
  // What was picked shows at once, until the server's answer is here.
  const [picked, setPicked] = useState<Record<string, Role | ''>>({}), [adding, setAdding] = useState<{ keys: boolean } | null>(null)
  const [inviting, setInviting] = useState<Role | null>(null), [sent, setSent] = useState(false)
  const add = useRef<HTMLButtonElement>(null)
  useEffect(() => setPicked({}), [b?.people])
  useEffect(() => { loadPeople().catch(() => { problem.value = 'The people couldn’t be loaded. Try again.' }) }, [])
  if (!b) return null
  const invites = !!all && canInvite(all), admin = b.role === 'admin', path = (person: string) => `/boards/${id}/people/${person}`
  const leave = () => { question.value = { title: `Leave ${b.board.name}?`, text: 'You and your agents don’t see it any more. To get back on it, somebody has to share it with you again.', label: 'Leave', wait: true, yes: async () => { if (await run('DELETE', path(me.id))) { close(); go('/') } } } }
  const remove = ({ id: person, name }: { id: string; name: string }) => { question.value = { title: `Remove ${name} from ${b.board.name}?`, text: 'They and their agents don’t see it any more, and their cards on it are no longer assigned. You can add them again.', label: 'Remove', yes: () => { put(person, ''); setTimeout(() => add.current?.focus()) } } }
  const set = async (person: string, role: Role | '') => {
    if (!role && person === me.id) return leave()
    if (!role) return remove(on.find((p) => p.id === person)!)
    return put(person, role)
  }
  const put = async (person: string, role: Role | '') => {
    setPicked((was) => ({ ...was, [person]: role }))
    const ok = await (role ? run('PUT', path(person), { role }, 'on:' + person) : run('DELETE', path(person)))
    if (!ok) setPicked(({ [person]: _, ...rest }) => rest)
  }
  const on = [...b.people, ...(all ?? []).filter((p) => picked[p.id] && !b.people.some((m) => m.id === p.id)).map((p) => ({ ...p, role: picked[p.id] as Role }))].filter((p) => picked[p.id] !== '')
  const more = all?.filter((p) => !on.some((m) => m.id === p.id)) ?? []
  const { teams, boardPeople: most } = session.value, full = !!most && on.length >= most
  const shut = () => { setAdding(null); add.current?.focus() }
  const r = adding && add.current!.getBoundingClientRect()
  return (
    <Dialog label={`Share ${b.board.name}`} width={520} close={close}>
      <div class="head slim"><h2>{admin ? 'Share' : 'Who is on'} {b.board.name}</h2><button class="ico big" aria-label="Close" onClick={close}><Close /></button></div>
      <div>{on.map((p) => {
        const role = picked[p.id] || p.role, mine = p.id === me.id
        return (
          <div class="srow" key={p.id}><Mug p={p} class="s40" />
            <div class="mid"><div class="strong">{p.name}</div>{mine ? <div class="hint">You</div> : p.invited && <div class="hint">Invited</div>}</div>
            {admin ? <Choose label={`What ${p.name} can do`} value={role} options={[...roles, mine ? out : off]} pick={(to) => set(p.id, to as Role)} mark={<State id={'on:' + p.id} />} />
              : <span class="hint">{roles.find((x) => x.id === role)!.name}</span>}
          </div>
        )
      })}</div>
      {admin ? full && !sent ? <p>At most {most} people can be on a board.</p> : (more.length > 0 || invites) && <div><Opener open={!!inviting && !sent} class="sec" button={add} disabled={sent} aria-haspopup={inviting ? undefined : 'menu'} aria-expanded={!!inviting || !!adding} onClick={(e: MouseEvent) => inviting ? setInviting(null) : setAdding({ keys: !e.detail })}>Add someone</Opener></div>
        : <Act class="btn sec" quiet act={async () => leave()}>Leave this board</Act>}
      {admin && on.length < 2 && !more.length && !invites && !full && <p>Nobody else {teams ? 'is on your team' : 'uses this Boardie'} yet.</p>}
      {inviting && <Inviting sent={() => setSent(true)} close={() => { setInviting(null); setSent(false); setTimeout(shut) }} leave={() => setInviting(null)} add={(person) => set(person, inviting)}>
        <div><p class="l">Access</p><Choose label="Access" value={inviting} options={roles} pick={(to) => setInviting(to as Role)} /></div>
      </Inviting>}
      <p class="hint">Someone’s agents can do what that person can do here, and never more.</p>
      {r && <div class="veil" onClick={(e) => { if (e.target === e.currentTarget) shut() }}>
        <Menu x={r.left} y={r.bottom + 6} above={r.top - 6} width={250} label="Add someone" take={adding.keys || 'menu'} close={shut}>
          {more.map((p) => <button key={p.id} class="item" role="menuitem" onClick={() => { shut(); set(p.id, 'write') }}><Mug p={p} class="s20" /><span class="cut">{p.name}</span></button>)}
          {invites && <button class="item" role="menuitem" data-apart={more.length > 0} onClick={() => { setAdding(null); setInviting('write') }}><Join />Invite someone new</button>}
        </Menu>
      </div>}
    </Dialog>
  )
}
