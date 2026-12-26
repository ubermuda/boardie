// The pages in front of the boards: first run, signing in, a new password, and
// approving an agent or the command line tool.
import { Check, DoorOpen, Link, SquareTerminal, UserRound, X } from 'lucide'
import type { ComponentChildren } from 'preact'
import { useEffect, useState } from 'preact/hooks'
import { ApiError, call } from './api'
import { Drift } from './drift'
import { fromCli } from './router'
import { session } from './store'
import { about, Access, Networks, shownWhere, Tick } from './settings'
import type { Agent, Asking, SignInSettings } from './types'
import { Act, bird, focus, icon, Logo, saving, Wait } from './ui'

const Terminal = icon(SquareTerminal, 28, 1.9), Joined = icon(Link, 20), Done = icon(Check, 20, 2.6), Failed = icon(X, 20, 2.6), Account = icon(UserRound, 20), Open = icon(DoorOpen, 20)

/** The bird above a title, which winks now and then. Its eye is a real hole, because what is behind it moves. */
const Bird = () => (
  <svg class="logo winks" width="52" height="52" viewBox={bird.box} aria-hidden="true">
    <mask id="eye" maskUnits="userSpaceOnUse" x="108" y="125" width="1010" height="1010"><path fill="#fff" d="M108 125h1010v1010H108z" /><circle fill="#000" cx="834" cy="374.6" r="50.2" /><path fill="none" stroke="#000" stroke-width="34" stroke-linecap="round" opacity="0" d="M779 390Q834 336 889 390" /></mask>
    <path mask="url(#eye)" d={bird.body} /><path d={bird.wing} />
  </svg>
)

export function Gate({ at }: { at: string }) {
  const s = session.value
  const page = at === 'sign-in' && fromCli ? <Connected /> : at === 'reset' ? <Reset /> : at === 'approve' && s.signedIn ? <Approve /> : s.state === 'setup' ? <SetUp /> : s.askLocal ? <AskLocal /> : <SignIn />
  return <div class="kb sides"><main class="gate">{page}</main><Drift /></div>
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

/** Two ways to use the app, side by side. Neither is the default. */
function SetUp() {
  const [at, go] = useState<'choose' | 'account' | 'without'>('choose'), back = () => go('choose')
  const { send, busy, alert } = useSend()
  if (at === 'account') return <NewAccount back={back} />
  if (at === 'without') return session.value.notLocal === 'hidden' ? <CountHidden back={back} /> : <NotYet back={back} />
  const without = async () => {
    if (!session.value.canSkip) return go('without')
    if (await send(() => call('POST', '/setup/skip'))) next()
  }
  return (
    <section>
      <Bird /><div><h1>Set up your boards</h1><p class="hint big">Choose how you get in. You can change this later in settings.</p></div>
      <div class="opts ways">
        <button type="button" class="opt" disabled={busy} onClick={() => go('account')}><Account /><span><span class="strong">Create an account</span><span class="hint">Sign in with an email and password, from any network. Sign-in can be turned off for your local network.</span></span></button>
        <button type="button" class="opt" {...saving(busy)} onClick={without}><Open /><span><span class="strong">Go without an account</span><span class="hint">No sign-in on your local network: anyone on it can open the app and change everything.{session.value.notLocal !== 'hidden' && ' Nobody gets in from a public network.'}</span></span></button>
      </div>
      {alert}
    </section>
  )
}

const how = <>in <code>.env</code>, run <code>docker compose up -d</code>, and reload this page.</>
/** What going without an account needs first, when this visit doesn’t count as local. */
const needs: Record<string, ComponentChildren> = {
  proxy: <><p>This visit comes through a reverse proxy that Boardie doesn’t know, so it can’t tell your local network from a public one.</p><p>List the proxy’s address in <code>BOARDIE_TRUSTED_PROXIES</code> {how}</p></>,
  address: <p>Without an account, the app only opens at its own address. Open the one in <code>BOARDIE_URL</code>, an IP address, or <code>localhost</code>.</p>,
  outside: <p>This visit comes from a public network, and without an account nobody gets in from there. Open this page from your local network to choose this.</p>,
}

/** Boardie can’t tell who is local here, so it says what that means and leaves it to the owner. */
function CountHidden({ back }: { back: () => void }) {
  const { send, alert } = useSend()
  return (
    <section>
      <Bird /><h1>Go without an account</h1>
      <p>Docker hides where visits come from, so Boardie can’t tell your local network from a public one. Without an account, it counts every visit that Docker hides as local.</p>
      <p>Anyone who can reach the app then gets in and can change everything. That includes people on a public network, if it can be reached from there.</p>
      {alert}
      <Act class="btn" act={async () => { const ok = await send(() => call('POST', '/setup/skip', { hiddenIsLocal: true })); if (ok) next(); return ok }}>Open your boards</Act>
      <button class="btn sec" type="button" onClick={back}>Back</button>
    </section>
  )
}

function NotYet({ back }: { back: () => void }) {
  return <section class="needs"><Bird /><h1>Go without an account</h1>{needs[session.value.notLocal ?? 'outside']}<button class="btn sec" type="button" ref={focus} onClick={back}>Back</button></section>
}

function NewAccount({ back }: { back: () => void }) {
  const [email, setEmail] = useState(''), [password, setPassword] = useState('')
  const { send, busy, setError, alert } = useSend()
  return (
    <form onSubmit={async (e) => {
      e.preventDefault()
      if (!email.includes('@') || !password) return setError('Enter your email and password.')
      if (password.length < 10) return setError('Use at least 10 characters for the password.')
      if (await send(() => call('POST', '/setup', { email, password }))) session.value = { ...session.value, state: 'open', signedIn: true, askLocal: true }
    }}>
      <Bird /><div><h1>Set up your boards</h1><p class="hint big">Create the one account for this install. After this, nobody else can sign up.</p></div>
      <div><label class="l" for="se">Email</label><input class="field" id="se" type="email" autocomplete="username" ref={focus} value={email} onInput={(e) => setEmail(e.currentTarget.value)} /></div>
      <div><label class="l" for="sp">Password</label><input class="field" id="sp" type="password" autocomplete="new-password" value={password} onInput={(e) => setPassword(e.currentTarget.value)} /><p class="hint" style="margin-top:6px">At least 10 characters.</p></div>
      {alert}
      <button class="btn" type="submit" {...saving(busy)}>Continue</button>
      <button class="btn sec" type="button" onClick={back}>Back</button>
    </form>
  )
}

function AskLocal() {
  const [value, pick] = useState<'ask' | 'skip'>('ask'), [hidden, setHidden] = useState(false)
  const { send, alert } = useSend()
  useEffect(() => { call<SignInSettings>('GET', '/settings/sign-in').then((r) => setHidden(r.data.notLocal === 'hidden'), () => {}) }, [])
  return (
    <section>
      <Bird /><div><h1>Sign in on your local network?</h1><p class="hint big">You can change this later in settings.</p></div>
      <div class="opts ways"><Networks value={value} pick={pick} hidden={hidden} /></div>
      {alert}
      <Act class="btn" act={async () => { const ok = await send(() => call('PATCH', '/settings/sign-in', { localSignIn: value, hiddenIsLocal: value === 'skip' && hidden })); if (ok) next(); return ok }}>Open your boards</Act>
    </section>
  )
}

function SignIn() {
  const s = session.value
  const [email, setEmail] = useState(''), [password, setPassword] = useState(''), [forgot, setForgot] = useState(false), [sent, setSent] = useState(false)
  const { send, busy, setError, alert } = useSend(), { send: start, alert: other } = useSend()
  useEffect(() => {
    const e = new URLSearchParams(location.search).get('oidc')
    if (e) setError(e === 'not-linked' ? `This ${s.oidcName} account isn’t the one connected here.${s.noPassword ? '' : ' To use it, sign in with your password and connect it in settings.'}` : `Signing in with ${s.oidcName} didn’t work. Try again.`)
  }, [])
  const provider = (kind: string) => s.oidcLinked && <Act class={kind} act={() => start(async () => { location.assign((await call<{ url: string }>('POST', '/oidc/start', { next: new URLSearchParams(location.search).get('next') ?? undefined })).data.url) })}>Continue with {s.oidcName}</Act>
  if (s.noPassword && (s.oidcLinked || s.state === 'open')) return (
    <section>
      <Bird /><h1>{s.oidcLinked ? 'Sign in' : 'Choose a password first'}</h1>
      {alert || other}
      {provider('btn')}
      <p class={s.oidcLinked ? 'hint' : ''}>{s.oidcLinked ? `If ${s.oidcName} doesn’t work any more` : 'What you signed in with before isn’t set up any more. To sign in again'}, run this on the server for a link to choose a password:</p>
      <p class="addr">boardie reset-password</p>
    </section>
  )
  if (s.noPassword) return (
    <section>
      <Bird /><h1>Open this from your local network</h1>
      <p>This install has no account, so nobody can sign in from a public network. On your local network it opens without sign-in, and there you can add an email and password in settings.</p>
      {alert}
      <p class="hint">If you are on that network and still see this, run this on the server for a link to choose a password:</p>
      <p class="addr">boardie reset-password</p>
    </section>
  )
  const address = <div><label class="l" for="ie">Email</label><input class="field" id="ie" type="email" autocomplete="username" ref={focus} value={email} onInput={(e) => setEmail(e.currentTarget.value)} /></div>
  if (forgot) return (
    <form onSubmit={async (e) => { e.preventDefault(); if (await send(() => call('POST', '/password/forgot', { email }))) setSent(true) }}>
      <Bird /><h1>Choose a new password</h1>
      {!s.canEmail ? <><p>This install can’t send email. Run this on the server to get a link:</p><p class="addr">boardie reset-password</p><p class="hint">With Docker Compose: docker compose exec app boardie reset-password</p></>
        : sent ? <p>If that’s the address of the account, a link is on its way, unless one was sent in the last 5 minutes. It works once, for one hour.</p>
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
      <Bird /><h1>Sign in</h1>
      {address}
      <div><label class="l" for="ip">Password</label><input class="field" id="ip" type="password" autocomplete="current-password" value={password} onInput={(e) => setPassword(e.currentTarget.value)} /></div>
      {alert || other}
      <button class="btn" type="submit" {...saving(busy)}>Sign in</button>
      {provider('btn sec')}
      <button class="link" type="button" onClick={() => setForgot(true)}>Forgot your password?</button>
    </form>
  )
}

function Reset() {
  // What was done is also kept for a reload, which follows when this browser was signed in.
  const [token] = useState(() => location.hash.slice(1)), [email, setEmail] = useState(''), [password, setPassword] = useState(''), [pause, setPause] = useState(false), [done, setDone] = useState<string>(history.state?.reset)
  const { send, busy, alert } = useSend()
  if (done || !token) return <section><Bird /><h1>{done ? 'Password changed' : 'This link is incomplete'}</h1><p>{!done ? 'Open the whole link, or ask for a new one.' : done === 'paused' ? 'Your agents and scripts are paused. Sign in with your new password to check them, and to resume those you trust.' : 'Sign in with your new password. Agents and scripts still have access. You can check them in settings.'}</p><a class="btn" data-plain href={done === 'paused' ? '/sign-in?next=/settings' : '/sign-in'}>Sign in</a></section>
  return (
    <form onSubmit={async (e) => { e.preventDefault(); if (await send(() => call('POST', '/password/reset', { token, password, pauseAgents: pause, ...(session.value.noPassword && { email }) }))) { const did = pause ? 'paused' : 'kept'; history.replaceState({ reset: did }, '', '/reset'); setDone(did) } }}>
      <Bird /><h1>Choose a new password</h1>
      {session.value.noPassword && <div><label class="l" for="re">Email</label><input class="field" id="re" type="email" autocomplete="username" value={email} onInput={(e) => setEmail(e.currentTarget.value)} /></div>}
      <div><label class="l" for="rp">New password</label><input class="field" id="rp" type="password" autocomplete="new-password" ref={focus} value={password} onInput={(e) => setPassword(e.currentTarget.value)} /><p class="hint" style="margin-top:6px">At least 10 characters. You’ll be signed out everywhere.</p></div>
      <Tick on={pause} set={setPause} label="Pause all agents and scripts" hint="Do this if someone else may have gotten in. You can resume them in settings." />
      {alert}
      <button class="btn" type="submit" {...saving(busy)}>Save password</button>
    </form>
  )
}

/** An agent that asked to connect. */
function Approve() {
  const id = new URLSearchParams(location.search).get('request') ?? ''
  const [ask, setAsk] = useState<Asking | null>(null), [name, setName] = useState(''), [reads, setReads] = useState(false), [others, setOthers] = useState<Agent[]>([])
  const { send, busy, alert } = useSend()
  const same = others.find((a) => a.name.toLowerCase() === name.trim().replace(/\s+/g, ' ').toLowerCase())
  useEffect(() => { call<Agent[]>('GET', '/agents').then((r) => setOthers(r.data), () => {}); send(async () => { const { data } = await call<Asking>('GET', '/approvals/' + encodeURIComponent(id)); setAsk(data); setName(data.name); setReads(data.readOnly) }) }, [])
  const answer = async (approve: boolean) => approve && same ? document.getElementById('an')!.focus() : send(async () => { location.assign((await call<{ url: string }>('POST', '/approvals/' + encodeURIComponent(id), { approve, name, readOnly: reads })).data.url) })
  if (!ask) return alert ? <section><Bird /><h1>This request has expired</h1><p>Go back to your agent and connect again.</p><a class="btn" data-plain href="/">Open your boards</a></section> : <Wait />
  return (
    <section>
      <div class="pair" aria-hidden="true"><i><Terminal /></i><Joined /><Logo size={52} /></div>
      <h1>Connect {name.trim() || 'this agent'} to your boards?</h1>
      <p>You can change its access or disconnect it at any time in settings.</p>
      <p class="hint">After this you go back to <strong>{ask.site}</strong>. Only connect it if you just asked for this.</p>
      <Access reads={reads} set={setReads} />
      <div><label class="l" for="an">Name</label><input class="field" id="an" maxLength={80} value={name} onInput={(e) => setName(e.currentTarget.value)} /><p class="hint" style="margin-top:6px">{shownWhere(reads)}</p></div>
      {same ? <div><p role="alert" class="alert">Another connection is already called “{same.name}”. Choose another name.</p><p class="hint">{about(same)}</p></div> : alert}
      <div class="acts even"><Act class="btn" disabled={busy} act={() => answer(true)}>Connect</Act><Act class="btn sec" disabled={busy} act={() => answer(false)}>Cancel</Act></div>
    </section>
  )
}

/** Where the command line tool sends the browser after the approval. */
function Connected() {
  const failed = fromCli === 'failed'
  return (
    <section>
      <div class="pair" aria-hidden="true"><i><Terminal /></i><span class={failed ? 'bad' : 'good'}>{failed ? <Failed /> : <Done />}</span><Logo size={52} flaps={!failed} /></div>
      <div><h1>{failed ? 'Not connected' : 'You’re connected'}</h1><p class="hint big">{failed ? <>To try again, run <code>boardie login</code> in your terminal.</> : 'You can close this page and go back to your terminal.'}</p></div>
      <a class={failed ? 'btn sec' : 'btn'} data-plain href="/">Open your boards</a>
    </section>
  )
}
