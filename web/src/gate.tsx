// The pages in front of the boards: first run, signing in, a new password, and
// approving an agent.
import { useEffect, useState } from 'preact/hooks'
import { ApiError, call } from './api'
import { session } from './store'
import { about, Networks } from './settings'
import type { Agent } from './types'
import { Act, focus, saving, Wait } from './ui'

const Art = () => (
  <div class="art" aria-hidden="true">
    <div><i class="h" /><i style="height:44px" /><i style="height:62px" /><i style="height:34px" /></div>
    <div style="margin-top:34px"><i class="h" /><i style="height:70px;background:#ffe08a" /><i style="height:38px" /></div>
    <div><i class="h" /><i style="height:34px" /></div>
  </div>
)

export function Gate({ at }: { at: string }) {
  const s = session.value
  const inner = at === 'reset' ? <Reset /> : s.state === 'setup' ? <><Art /><SetUp /></> : at === 'approve' && s.signedIn ? <Approve /> : s.askLocal ? <><Art /><AskLocal /></> : <SignIn />
  return <div class="kb"><main class="gate">{inner}</main></div>
}

/** Where to go once signed in. Only addresses of this app count. */
function next() {
  const to = new URLSearchParams(location.search).get('next')
  if (to?.startsWith('/') && !to.startsWith('//') && !to.includes('\\')) return location.assign(to)
  if (location.pathname === '/sign-in' || location.pathname === '/reset') return location.assign('/')
  location.reload()
}

function useSend() {
  const [error, setError] = useState(''), [busy, setBusy] = useState(false)
  const send = async (fn: () => Promise<unknown>) => {
    if (busy) return false
    setBusy(true); setError('')
    try { await fn(); return true } catch (e) { setError(e instanceof ApiError ? e.message : 'The server can’t be reached. Try again.'); return false } finally { setBusy(false) }
  }
  return { send, busy, setError, alert: error && <p role="alert" class="alert">{error}</p> }
}

function SetUp() {
  const [account, setAccount] = useState(!session.value.canSkip)
  return account ? <NewAccount back={session.value.canSkip ? () => setAccount(false) : undefined} /> : <SkipAccount other={() => setAccount(true)} />
}

/** On the local network the app works without an account. */
function SkipAccount({ other }: { other: () => void }) {
  const { send, alert } = useSend()
  return (
    <section>
      <div><h1>Set up your boards</h1><p class="hint big">You’re on your local network, so you don’t need an account.</p></div>
      <p>Anyone on this network can open the app and change anything in it. Nobody can get in from anywhere else.</p>
      <p class="hint">You can add an email and password later in settings.</p>
      {alert}
      <Act class="btn" act={async () => { const ok = await send(() => call('POST', '/setup/skip')); if (ok) next(); return ok }}>Open your boards</Act>
      <button class="btn sec" type="button" onClick={other}>Create an account instead</button>
    </section>
  )
}

function NewAccount({ back }: { back: (() => void) | undefined }) {
  const [email, setEmail] = useState(''), [password, setPassword] = useState('')
  const { send, busy, setError, alert } = useSend()
  return (
    <form onSubmit={async (e) => {
      e.preventDefault()
      if (!email.includes('@') || !password) return setError('Enter your email and password.')
      if (password.length < 10) return setError('Use at least 10 characters for the password.')
      if (await send(() => call('POST', '/setup', { email, password }))) session.value = { ...session.value, state: 'open', signedIn: true, askLocal: true }
    }}>
      <div><h1>Set up your boards</h1><p class="hint big">Create the one account for this install. After this, nobody else can sign up.</p></div>
      <div><label class="l" for="se">Email</label><input class="field" id="se" type="email" autocomplete="username" ref={focus} value={email} onInput={(e) => setEmail(e.currentTarget.value)} /></div>
      <div><label class="l" for="sp">Password</label><input class="field" id="sp" type="password" autocomplete="new-password" value={password} onInput={(e) => setPassword(e.currentTarget.value)} /><p class="hint" style="margin-top:6px">At least 10 characters.</p></div>
      {alert}
      <button class="btn" type="submit" {...saving(busy)}>Continue</button>
      {back && <button class="btn sec" type="button" onClick={back}>Back</button>}
    </form>
  )
}

function AskLocal() {
  const [value, pick] = useState<'ask' | 'skip'>('ask')
  const { send, alert } = useSend()
  return (
    <section>
      <div><h1>Sign in at home?</h1><p class="hint big">Choose what happens when you open the app from your local network. You can change this later.</p></div>
      <Networks value={value} pick={pick} />
      <p class="hint">Connections from anywhere else always need sign-in.</p>
      {alert}
      <Act class="btn" act={async () => { const ok = await send(() => call('PATCH', '/settings/sign-in', { localSignIn: value })); if (ok) next(); return ok }}>Open your boards</Act>
    </section>
  )
}

function SignIn() {
  const s = session.value
  const [email, setEmail] = useState(''), [password, setPassword] = useState(''), [forgot, setForgot] = useState(false), [sent, setSent] = useState(false)
  const { send, busy, setError, alert } = useSend(), { send: start, alert: other } = useSend()
  useEffect(() => {
    const e = new URLSearchParams(location.search).get('oidc')
    if (e) setError(e === 'not-linked' ? `This ${s.oidcName} sign-in isn’t linked yet. Sign in with your password, then connect it in settings.` : `Signing in with ${s.oidcName} didn’t work. Try again.`)
  }, [])
  if (s.noPassword) return (
    <section>
      <h1>Open this from your local network</h1>
      <p>This install has no password, so it only opens on its own network. There you can add an email and password in settings, to get in from anywhere.</p>
      {alert || other}
      {s.oidcName && <Act class="btn" act={() => start(async () => { location.assign((await call<{ url: string }>('POST', '/oidc/start', {})).data.url) })}>Continue with {s.oidcName}</Act>}
      <p class="hint">If you are on that network and still see this, run this on the server for a link to choose a password:</p>
      <p class="addr">kanban reset-password</p>
    </section>
  )
  const address = <div><label class="l" for="ie">Email</label><input class="field" id="ie" type="email" autocomplete="username" ref={focus} value={email} onInput={(e) => setEmail(e.currentTarget.value)} /></div>
  if (forgot) return (
    <form onSubmit={async (e) => { e.preventDefault(); if (await send(() => call('POST', '/password/forgot', { email }))) setSent(true) }}>
      <h1>Choose a new password</h1>
      {!s.canEmail ? <><p>This install can’t send email. Run this on the server to get a link:</p><p class="addr">kanban reset-password</p><p class="hint">With Docker Compose: docker compose exec app kanban reset-password</p></>
        : sent ? <p>If that’s the address of the account, a link is on its way. It works once, for one hour.</p>
        : <>{address}{alert}<button class="btn" type="submit" {...saving(busy)}>Email me a link</button></>}
      <button class="btn sec" type="button" onClick={() => { setForgot(false); setSent(false) }}>Back to sign-in</button>
    </form>
  )
  return (
    <form onSubmit={async (e) => {
      e.preventDefault()
      if (!email.includes('@') || !password) return setError('Enter your email and password.')
      if (await send(() => call('POST', '/session', { email, password }))) next()
    }}>
      <h1>Sign in</h1>
      {address}
      <div><label class="l" for="ip">Password</label><input class="field" id="ip" type="password" autocomplete="current-password" value={password} onInput={(e) => setPassword(e.currentTarget.value)} /></div>
      {alert || other}
      <button class="btn" type="submit" {...saving(busy)}>Sign in</button>
      {s.oidcName && <Act class="btn sec" act={() => start(async () => { location.assign((await call<{ url: string }>('POST', '/oidc/start', {})).data.url) })}>Continue with {s.oidcName}</Act>}
      <button class="link" type="button" onClick={() => setForgot(true)}>Forgot your password?</button>
    </form>
  )
}

function Reset() {
  const [token] = useState(() => location.hash.slice(1)), [email, setEmail] = useState(''), [password, setPassword] = useState(''), [done, setDone] = useState(false)
  const { send, busy, alert } = useSend()
  if (done || !token) return <section><h1>{done ? 'Password changed' : 'This link is incomplete'}</h1><p>{done ? 'Sign in with your new password.' : 'Open the whole link, or ask for a new one.'}</p><a class="btn" data-plain href="/sign-in">Sign in</a></section>
  return (
    <form onSubmit={async (e) => { e.preventDefault(); if (await send(() => call('POST', '/password/reset', { token, password, ...(session.value.noPassword && { email }) }))) { history.replaceState(null, '', '/reset'); setDone(true) } }}>
      <h1>Choose a new password</h1>
      {session.value.noPassword && <div><label class="l" for="re">Email</label><input class="field" id="re" type="email" autocomplete="username" value={email} onInput={(e) => setEmail(e.currentTarget.value)} /></div>}
      <div><label class="l" for="rp">New password</label><input class="field" id="rp" type="password" autocomplete="new-password" ref={focus} value={password} onInput={(e) => setPassword(e.currentTarget.value)} /><p class="hint" style="margin-top:6px">At least 10 characters. You’ll be signed out everywhere.</p></div>
      {alert}
      <button class="btn" type="submit" {...saving(busy)}>Save password</button>
    </form>
  )
}

/** An agent that asked to connect. */
function Approve() {
  const id = new URLSearchParams(location.search).get('request') ?? ''
  const [ask, setAsk] = useState<{ name: string; site: string } | null>(null), [name, setName] = useState(''), [others, setOthers] = useState<Agent[]>([])
  const { send, busy, alert } = useSend()
  const same = others.find((a) => a.name.toLowerCase() === name.trim().replace(/\s+/g, ' ').toLowerCase())
  useEffect(() => { call<Agent[]>('GET', '/agents').then((r) => setOthers(r.data), () => {}); send(async () => { const { data } = await call<{ name: string; site: string }>('GET', '/approvals/' + encodeURIComponent(id)); setAsk(data); setName(data.name) }) }, [])
  const answer = async (approve: boolean) => approve && same ? document.getElementById('an')!.focus() : send(async () => { location.assign((await call<{ url: string }>('POST', '/approvals/' + encodeURIComponent(id), { approve, name })).data.url) })
  if (!ask) return alert ? <section><h1>This request has expired</h1><p>Go back to your agent and connect again.</p><a class="btn" data-plain href="/">Open your boards</a></section> : <Wait />
  return (
    <section>
      <svg width="88" height="40" viewBox="0 0 88 40" aria-hidden="true"><rect x="1" y="2" width="36" height="36" rx="10" fill="#ffe08a" /><path d="M12 14l6 6-6 6M20 27h8" stroke="#14171c" stroke-width="2.6" fill="none" stroke-linecap="round" stroke-linejoin="round" /><path d="M41 20h6" stroke="currentColor" stroke-width="2.6" stroke-linecap="round" /><rect x="51" y="2" width="36" height="36" rx="10" fill="#1d4fd7" /><rect x="58" y="10" width="6" height="20" rx="1.5" fill="#fff" /><rect x="66" y="10" width="6" height="12" rx="1.5" fill="#fff" /><rect x="74" y="10" width="6" height="16" rx="1.5" fill="#fff" /></svg>
      <h1>Connect {name.trim() || 'this agent'} to your boards?</h1>
      <p>It will be able to view, change and delete anything on your boards. You can disconnect it at any time in settings.</p>
      <p class="hint">After this you go back to <strong>{ask.site}</strong>. Only connect it if you just asked for this.</p>
      <div><label class="l" for="an">Name</label><input class="field" id="an" maxLength={80} value={name} onInput={(e) => setName(e.currentTarget.value)} /><p class="hint" style="margin-top:6px">Shown next to every change it makes.</p></div>
      {same ? <div><p role="alert" class="alert">Another connection is already called “{same.name}”. Choose another name.</p><p class="hint">{about(same)}</p></div> : alert}
      <div class="acts even"><Act class="btn" disabled={busy} act={() => answer(true)}>Connect</Act><Act class="btn sec" disabled={busy} act={() => answer(false)}>Cancel</Act></div>
    </section>
  )
}
