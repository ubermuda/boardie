import type { ComponentChildren } from 'preact'
import { useEffect, useRef, useState } from 'preact/hooks'
import { ApiError, call } from './api'
import { harnesses, skill, type Step } from './harnesses'
import { path } from './router'
import { loadAgents, online, problem, run, session, shownAgents } from './store'
import { setTheme, theme, type Theme } from './theme'
import { toast } from './toast'
import type { Agent, SignInSettings } from './types'
import { Act, Dialog, Edit, focus, question, saving, State, Wait, when } from './ui'

const tabs = [['', 'Agents and scripts'], ['sign-in', 'Sign-in'], ['appearance', 'Appearance']] as const

export function SettingsScreen({ tab }: { tab: string }) {
  return (
    <main class="page"><div class="wrap thin">
      <h1 class="gapped">Settings</h1>
      <nav class="tabs" aria-label="Settings">{tabs.map(([id, label]) => <a key={id} class="tab" aria-current={tab === id ? 'page' : undefined} href={'/settings' + (id && '/' + id)}>{label}</a>)}</nav>
      {tab === 'appearance' ? <Appearance /> : !session.value.signedIn ? <SignInFirst /> : tab === 'sign-in' ? <SignIn /> : <Agents />}
      <p class="foot"><a data-plain href="/api">API reference</a><a data-plain href="/source.tar.gz">Source code</a><span>Version {session.value.version}</span></p>
    </div></main>
  )
}

const SignInFirst = () => (
  <><h2>Sign in to change this</h2><p class="gapped lead">You’re in without signing in, because this device is on your local network. These settings decide who has access, so they need your password.</p><a class="btn" data-plain href={'/sign-in?next=' + encodeURIComponent(path.value)}>Sign in</a></>
)

/* Agents and scripts */

function Agents() {
  const all = shownAgents.value
  const [open, setOpen] = useState(false)
  useEffect(() => { loadAgents().catch(() => { problem.value = 'The list couldn’t be loaded. Try again.' }) }, [])
  return (
    <>
      <h2>Agents and scripts</h2>
      <p class="lead gapped">Connect AI agents and scripts to your boards. Each one can do anything you can do on a board, and its changes show under its name.</p>
      <Connect />
      <div class="row"><div class="grow"><p class="strong">Scripts, and agents that can’t sign in</p><p class="hint">They use a key instead. The <a data-plain href="/api">API reference</a> says how.</p></div><button class="btn sm sec" onClick={() => setOpen(true)}>Create a key</button></div>
      <h2 class="next">Connected</h2>
      {!all && <Wait />}
      {all?.length === 0 && <p class="none">Nothing is connected yet.</p>}
      {all?.map((a) => <AgentLine key={a.id} a={a} />)}
      {open && <AddAgent close={() => setOpen(false)} />}
    </>
  )
}

function Connect() {
  const [id, pick] = useState(harnesses[0]!.id)
  const h = harnesses.find((x) => x.id === id)!
  return (
    <div class="connect">
      <div><label class="l" for="hs">Which agent do you use?</label><select class="field" id="hs" value={id} onChange={(e) => pick(e.currentTarget.value)}>{harnesses.map((x) => <option key={x.id} value={x.id}>{x.name}</option>)}</select></div>
      {h.steps(location.origin).map((s) => <CodeStep key={id + s.code} s={s} />)}
      {h.note && <p class="hint">{h.note}</p>}
      <details><summary>Or use the command line</summary><div class="connect">
        <p>For agents that work in a shell. Install the command first, as <span class="mono">docs/cli.md</span> in the <a data-plain href="/source.tar.gz">source code</a> explains.</p>
        <CodeStep key={'login'} s={{ say: 'Sign in. Your browser opens, and you approve it there.', code: 'kanban login ' + location.origin }} />
        <CodeStep key={'skill' + id} s={skill(id, location.origin)} />
      </div></details>
    </div>
  )
}

function CodeStep({ s }: { s: Step }) {
  const [copied, setCopied] = useState(false), code = useRef<HTMLPreElement>(null)
  const blocked = () => { getSelection()?.selectAllChildren(code.current!); toast('Copying was blocked. The text is selected, so you can copy it yourself.') }
  const copy = () => navigator.clipboard?.writeText(s.code).then(() => { setCopied(true); setTimeout(() => setCopied(false), 2000) }, blocked) ?? blocked()
  return <div><p>{s.say}</p><div class="code"><pre ref={code} tabIndex={0}>{s.code}</pre><button class="btn sm" onClick={copy}>{copied ? 'Copied' : 'Copy'}</button></div></div>
}

export const about = (a: Agent) => `${a.kind === 'key' ? `Uses a key ending in ${a.keyEnding}` : 'Approved in the browser'}. ${a.lastActiveAt ? 'Last active: ' + when(a.lastActiveAt).replace(/^./, (c) => c.toLowerCase()) : 'Not used yet'}`

function AgentLine({ a }: { a: Agent }) {
  const [editing, setEditing] = useState(false)
  const cut = () => { question.value = { title: `Disconnect ${a.name}?`, text: 'It will lose access right away. Its past changes and comments will stay.', label: 'Disconnect', wait: true, yes: async () => { if (await run('DELETE', '/agents/' + a.id)) toast(`${a.name} is disconnected`) } } }
  return (
    <div class="row"><div class="grow">
      {editing ? <Edit aria-label="Name" take={focus} maxLength={80} value={a.name} save={(name) => run('PATCH', '/agents/' + a.id, { name }, a.id)} done={() => setEditing(false)} /> : <p class="strong">{a.name}<State id={a.id} /></p>}
      <p class="hint">{about(a)}</p></div>
      <button class="btn sm sec" onClick={() => setEditing(true)}>Rename</button><button class="btn sm sec bad" onClick={cut}>Disconnect</button>
    </div>
  )
}

function useForm() {
  const [error, setError] = useState(''), [busy, setBusy] = useState(false)
  const send = async <T,>(fn: () => Promise<T>): Promise<T | undefined> => {
    if (busy) return
    if (!online.value) { setError('You’re offline. Try again once the connection is back.'); return }
    setBusy(true); setError('')
    try { return await fn() } catch (e) { setError(e instanceof ApiError ? e.message : 'The server can’t be reached. Try again.') } finally { setBusy(false) }
    return
  }
  return { send, busy, alert: error && <p role="alert" class="alert">{error}</p> }
}

function AddAgent({ close }: { close: () => void }) {
  const [name, setName] = useState(''), [key, setKey] = useState(''), [copied, setCopied] = useState(false)
  const { send, busy, alert } = useForm()
  const make = async (e: Event) => {
    e.preventDefault()
    const v = await send(() => call<{ key: string }>('POST', '/agents', { name }))
    if (v) setKey(v.data.key)
  }
  const copy = () => navigator.clipboard?.writeText(key).then(() => setCopied(true), blocked) ?? blocked()
  const blocked = () => { document.querySelector<HTMLInputElement>('#key')?.select(); toast('Copying was blocked. The key is selected, so you can copy it yourself.') }
  if (key) return (
    <Dialog label={`Key for ${name}`} width={500} close={close}>
      <h2>Key for {name.trim()}</h2>
      <div><p class="strong" style="margin-bottom:8px">Copy this key now. You won’t be able to see it again.</p>
        <div class="acts"><input class="field" id="key" aria-label="Key" readOnly value={key} onFocus={(e) => e.currentTarget.select()} /><button class="btn" ref={focus} onClick={copy}>{copied ? 'Copied' : 'Copy'}</button></div>
        <p class="hint" style="margin-top:8px">Works with the API and MCP. Use a separate key for each agent or script, so you can tell them apart.</p></div>
      <button class="btn sec" onClick={close}>Done</button>
    </Dialog>
  )
  return (
    <Dialog label="Create a key" width={500} close={close}>
      <h2>Create a key</h2>
      <form class="stack" onSubmit={make}>
        <div><label class="l" for="ag">Name</label><input class="field" id="ag" ref={focus} maxLength={80} value={name} onInput={(e) => setName(e.currentTarget.value)} /><p class="hint" style="margin-top:6px">Shown next to every change it makes. For example: Claude Code, or Backup script.</p></div>
        {alert}
        <div class="acts"><button class="btn" type="submit" {...saving(busy)}>Create key</button><button class="btn sec" type="button" onClick={close}>Cancel</button></div>
      </form>
    </Dialog>
  )
}

/* Sign-in */

export const networks = [['ask', 'Ask me to sign in', 'Safest if other people use your network.'], ['skip', 'Skip sign-in', 'Anyone on your network can open the app and change anything in it.']] as const
export function Networks({ value, pick, only }: { value: string; pick: (v: 'ask' | 'skip') => void; only?: boolean }) {
  return <>{networks.map(([id, label, text]) => <Option key={id} on={value === id} off={!!only && value !== id} pick={() => pick(id)}><span class="strong">{label}{value === id && <State id="networks" />}</span><span class="hint">{text}</span></Option>)}</>
}
const Option = ({ on, off, pick, children }: { on: boolean; off?: boolean; pick: () => void; children: ComponentChildren }) => <button type="button" class="opt" aria-pressed={on} disabled={off} onClick={pick}><span class="dot" /><span>{children}</span></button>

const why: Record<string, string> = {
  outside: 'This device isn’t on the local network, so it always has to sign in.',
  proxy: 'This connection comes through a reverse proxy the app doesn’t know, so it always has to sign in. List the proxy in KANBAN_TRUSTED_PROXIES to change that.',
  hidden: 'Docker hides where this connection comes from, so it always has to sign in. The install guide explains what to do.',
  address: 'This isn’t the app’s own address, so it always has to sign in here.',
}

function SignIn() {
  const [s, set] = useState<SignInSettings | null>(null)
  const [changing, setChanging] = useState(false)
  const load = () => call<SignInSettings>('GET', '/settings/sign-in').then((a) => set(a.data), () => { problem.value = 'The settings couldn’t be loaded. Try again.' })
  useEffect(() => {
    load()
    const result = new URLSearchParams(location.search).get('oidc')
    if (result) { problem.value = `Connecting ${session.value.oidcName} didn’t work. Try again.`; history.replaceState(history.state, '', location.pathname) }
  }, [])
  if (!s) return <Wait />
  const pick = async (v: 'ask' | 'skip') => {
    const was = s
    set({ ...s, localSignIn: v })
    if (!await run('PATCH', '/settings/sign-in', { localSignIn: v }, 'networks')) set(was)
  }
  const link = async () => { const r = await run<{ url: string }>('POST', '/oidc/start', { link: true }); if (r) location.assign(r.url); return r }
  const name = session.value.oidcName, closed = !s.email && !s.oidcLinked
  const unlink = () => { question.value = { title: `Disconnect ${name}?`, text: `You won’t be able to sign in with ${name} until you connect it again.`, label: 'Disconnect', wait: true, yes: async () => { if (await run('DELETE', '/oidc')) { await load(); toast(`${name} is disconnected`) } } } }
  return (
    <>
      <h2>On your local network</h2>
      <div class="opts"><Networks value={s.localSignIn === 'unset' ? 'ask' : s.localSignIn} pick={pick} only={closed} /></div>
      <p class="hint" style="margin-bottom:32px">{closed ? 'Nobody can get in from anywhere else. To change that, or to ask for sign-in here, add an email and password.' : 'Connections from anywhere else always need sign-in.'}{!s.local && s.notLocal && <><br />{why[s.notLocal]}</>}</p>
      <h2>Ways to sign in</h2>
      <div class="row"><div class="grow"><p class="strong">Email and password</p><p class="hint">{s.email || 'Not set up'}</p></div><button class="btn sm sec" onClick={() => setChanging(true)}>{s.email ? 'Change password' : 'Add'}</button></div>
      {name && <div class="row"><div class="grow"><p class="strong">{name}</p><p class="hint">{s.oidcLinked ? 'Connected' : 'Not connected yet'}</p></div>
        {s.oidcLinked ? <button class="btn sm sec bad" onClick={unlink}>Disconnect</button> : <Act class="btn sm sec" act={link}>Connect</Act>}</div>}
      {!closed && <div class="row"><Act class="btn sec" act={async () => { const ok = await run('DELETE', '/session'); if (ok) location.assign('/'); return ok }}>Sign out</Act></div>}
      {changing && (s.email ? <ChangePassword close={() => setChanging(false)} /> : <AddPassword close={() => setChanging(false)} done={load} />)}
    </>
  )
}

function AddPassword({ close, done }: { close: () => void; done: () => void }) {
  const [email, setEmail] = useState(''), [password, setPassword] = useState('')
  const { send, busy, alert } = useForm()
  return (
    <Dialog label="Add an email and password" width={440} close={close}>
      <h2>Add an email and password</h2>
      <p>With these you can get in from anywhere. From then on, changing who has access needs them too, also on your local network.</p>
      <form class="stack" onSubmit={async (e) => { e.preventDefault(); if (await send(() => call('PUT', '/password', { email, password }))) { session.value = { ...session.value, noPassword: false }; done(); close(); toast('Email and password added') } }}>
        <div><label class="l" for="ae">Email</label><input class="field" id="ae" type="email" autocomplete="username" ref={focus} value={email} onInput={(e) => setEmail(e.currentTarget.value)} /></div>
        <div><label class="l" for="ap">Password</label><input class="field" id="ap" type="password" autocomplete="new-password" value={password} onInput={(e) => setPassword(e.currentTarget.value)} /><p class="hint" style="margin-top:6px">At least 10 characters.</p></div>
        {alert}
        <div class="acts"><button class="btn" type="submit" {...saving(busy)}>Add</button><button class="btn sec" type="button" onClick={close}>Cancel</button></div>
      </form>
    </Dialog>
  )
}

function ChangePassword({ close }: { close: () => void }) {
  const [current, setCurrent] = useState(''), [password, setPassword] = useState('')
  const { send, busy, alert } = useForm()
  return (
    <Dialog label="Change password" width={440} close={close}>
      <h2>Change password</h2>
      <form class="stack" onSubmit={async (e) => { e.preventDefault(); if (await send(() => call('POST', '/password', { current, password }))) { close(); toast('Password changed. Other browsers were signed out.') } }}>
        <input type="text" autocomplete="username" hidden />
        <div><label class="l" for="pc">Current password</label><input class="field" id="pc" type="password" autocomplete="current-password" ref={focus} value={current} onInput={(e) => setCurrent(e.currentTarget.value)} /></div>
        <div><label class="l" for="pn">New password</label><input class="field" id="pn" type="password" autocomplete="new-password" value={password} onInput={(e) => setPassword(e.currentTarget.value)} /><p class="hint" style="margin-top:6px">At least 10 characters.</p></div>
        {alert}
        <div class="acts"><button class="btn" type="submit" {...saving(busy)}>Change password</button><button class="btn sec" type="button" onClick={close}>Cancel</button></div>
      </form>
    </Dialog>
  )
}

/* Appearance */

const themes: [Theme, string][] = [['system', 'Match my device'], ['light', 'Light'], ['dark', 'Dark']]
const Appearance = () => (
  <><h2>Appearance</h2><div class="opts">{themes.map(([id, label]) => <Option key={id} on={theme.value === id} pick={() => setTheme(id)}><span class="strong">{label}</span></Option>)}</div></>
)
