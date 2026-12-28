// The pages in front of the boards: first run, signing in, a new password, and
// approving an agent or the command line tool.
import { Check, DoorOpen, Link, Lock, Plus as Cross, SquareTerminal, UserRound, X } from 'lucide'
import type { ComponentChildren } from 'preact'
import { useEffect, useState } from 'preact/hooks'
import { call, get } from './api'
import { Drift } from './drift'
import { Delete, Download } from './leaving'
import { fromCli } from './router'
import { Waiting } from './waiting'
import { session } from './store'
import { about, active, Access, chooseAgain, Code, codeSent, Email, EmailCode, type Hue, Hues, hues, Networks, Password, shownWhere, Tick, typeCode, useForm, useLink, Vouch, wrongCode } from './settings'
import type { Agent, Asking, Confirming, Invited, Session, SignInSettings } from './types'
import { Act, bird, focus, icon, Logo, Mug, saving, Wait } from './ui'

const Terminal = icon(SquareTerminal, 28, 1.9), Joined = icon(Link, 20), Done = icon(Check, 20, 2.6), Failed = icon(X, 20, 2.6), Account = icon(UserRound, 20), Open = icon(DoorOpen, 20), Locked = icon(Lock), New = icon(Cross, 34, 2)

/** The bird above a title, which winks now and then. Its eye is a real hole, because what is behind it moves. */
const Bird = () => (
  <svg class="logo winks" width="52" height="52" viewBox={bird.box} aria-hidden="true">
    <mask id="eye" maskUnits="userSpaceOnUse" x="108" y="125" width="1010" height="1010"><path fill="#fff" d="M108 125h1010v1010H108z" /><circle fill="#000" cx="834" cy="374.6" r="50.2" /><path fill="none" stroke="#000" stroke-width="34" stroke-linecap="round" opacity="0" d="M779 390Q834 336 889 390" /></mask>
    <path mask="url(#eye)" d={bird.body} /><path d={bird.wing} />
  </svg>
)

export function Gate({ at }: { at: string }) {
  const s = session.value, [other, setOther] = useState(false)
  const page = at === 'sign-in' && fromCli ? <Connected /> : at === 'reset' ? <Reset /> : at === 'join' ? location.search === '?no' ? <Decline /> : <Join /> : at === 'waiting' ? <Waiting><Bird /></Waiting> : s.state === 'setup' ? <SetUp /> : s.state === 'who' ? <Who /> : s.state === 'paused' ? <Paused /> : s.state !== 'open' ? s.known && !other ? <Returning other={() => setOther(true)} /> : <SignIn /> : s.terms?.changed ? <NewTerms /> : !s.person!.named ? <YourName /> : s.askLocal ? <AskLocal /> : <Approve />
  return <div class="kb sides"><main class="gate">{page}</main><Drift /></div>
}

/** Where to go once signed in. Only addresses of this app count. */
function next() {
  const to = new URLSearchParams(location.search).get('next')
  if (to?.startsWith('/') && !to.startsWith('//') && !/[\\\t\r\n]/.test(to)) return location.assign(to)
  if (/^\/(sign-in|reset|join)/.test(location.pathname)) return location.assign('/')
  location.reload()
}

/** The page to come back to from another site: the one in the address, or this one. */
function here() {
  const at = location.pathname + location.search, to = new URLSearchParams(location.search).get('next') ?? (/^\/(sign-in|reset|join)\b/.test(at) ? '' : at)
  return to.length > 1 && to.length <= 1000 ? to : undefined
}

/** Goes on to the next question, or to the boards when there is none left. */
async function onward() {
  const s = await get<Session>('/session')
  if (s.state === 'open' && s.person!.named && !s.askLocal && !s.terms?.changed) next()
  else session.value = s
}

/** Two ways to use the app, side by side. Neither is the default. */
function SetUp() {
  const [at, go] = useState<'choose' | 'account' | 'without'>('choose'), back = () => go('choose')
  const { send, busy, alert } = useForm()
  if (at === 'account') return <NewAccount back={back} />
  if (at === 'without') return session.value.notLocal === 'hidden' ? <CountHidden back={back} /> : <NotYet back={back} />
  const without = async () => {
    if (!session.value.canSkip) return go('without')
    await send(() => call('POST', '/setup/skip').then(onward))
  }
  return (
    <section>
      <Bird /><div><h1>Set up your boards</h1><p class="hint big">Choose how people get in. You can change this later in settings.</p></div>
      <div class="opts ways">
        <button type="button" class="opt" disabled={busy} onClick={() => go('account')}><Account /><span><span class="strong">Create an account</span><span class="hint">Everyone signs in with their own email and password, from any network. You invite who you want.</span></span></button>
        <button type="button" class="opt" {...saving(busy)} onClick={without}><Open /><span><span class="strong">Go without an account</span><span class="hint">On your local network, people just pick who they are: anyone on it can get in and add themselves.{session.value.notLocal !== 'hidden' && ' Nobody gets in from a public network.'}</span></span></button>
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
  const { send, alert } = useForm()
  return (
    <section>
      <Bird /><h1>Go without an account</h1>
      <p>Docker hides where visits come from, so Boardie can’t tell your local network from a public one. Without an account, it counts every visit that Docker hides as local.</p>
      <p>Anyone who can reach the app then gets in, and can pick who they are or add themselves. That includes people on a public network, if it can be reached from there.</p>
      {alert}
      <Act class="btn" act={() => send(() => call('POST', '/setup/skip', { hiddenIsLocal: true }).then(onward))}>Open your boards</Act>
      <button class="btn sec" type="button" onClick={back}>Back</button>
    </section>
  )
}

function NotYet({ back }: { back: () => void }) {
  return <section class="needs"><Bird /><h1>Go without an account</h1>{needs[session.value.notLocal ?? 'outside']}<button class="btn sec" type="button" ref={focus} onClick={back}>Back</button></section>
}

function NewAccount({ back }: { back: () => void }) {
  const [email, setEmail] = useState(''), [password, setPassword] = useState('')
  const { send, busy, alert } = useForm()
  return (
    <form onSubmit={(e) => { e.preventDefault(); send(() => call('POST', '/setup', { email, password }).then(onward)) }}>
      <Bird /><div><h1>Set up your boards</h1><p class="hint big">Create your own account first. You can invite others later, and nobody else can sign up.</p></div>
      <Email value={email} set={setEmail} first />
      <Password value={password} set={setPassword} fresh />
      {alert}
      <End back={back}><button class="btn" type="submit" {...saving(busy)}>Continue</button></End>
    </form>
  )
}

function AskLocal() {
  const [value, pick] = useState<'ask' | 'skip'>('ask'), [hidden, setHidden] = useState(false)
  const { send, alert } = useForm()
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

type Send = ReturnType<typeof useForm>['send']
const Provider = ({ kind, send, body }: { kind: string; send: Send; body?: object }) => <Act class={kind} act={() => send(async () => { location.assign((await call<{ url: string }>('POST', '/oidc/start', { next: here(), ...body })).data.url) })}>Continue with {session.value.oidcName}</Act>
const NoProvider = () => <><p class="hint">If {session.value.oidcName ?? 'what you signed in with before'} doesn’t work any more, run this on the server for a link to choose a password:</p><p class="addr">boardie reset-password</p></>

function Forgot({ back }: { back: () => void }) {
  const [email, setEmail] = useState(''), [sent, setSent] = useState(false), { send, busy, alert } = useForm()
  return (
    <form onSubmit={async (e) => { e.preventDefault(); if (await send(() => call('POST', '/password/forgot', { email }))) setSent(true) }}>
      <Bird /><h1>Choose a new password</h1>
      {!session.value.canEmail ? <><p>This install can’t send email. Whoever runs it can get you a link with this, on the server:</p><p class="addr">boardie reset-password you@example.com</p><p class="hint">With Docker Compose: docker compose exec app boardie reset-password you@example.com</p></>
        : sent ? <p>If somebody here has that address, a link is on its way, unless one was sent in the last 5 minutes. It works once, for one hour.</p>
        : <><Email value={email} set={setEmail} first />{alert}<button class="btn" type="submit" {...saving(busy)}>Email me a link</button></>}
      <button class="btn sec" type="button" onClick={back}>Back</button>
    </form>
  )
}

/* Who somebody is: picked, added, or invited. */

const Steps = () => <svg class="steps" width="142" height="15" viewBox="0 0 142 15" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">{[...Array(9).keys()].map((i) => <g key={i} style={`--i:${i}`} transform={`translate(${7 + 16 * i} ${i % 2 ? 4.5 : 10.5}) rotate(${i % 2 ? 82 : 98})`}><path d="M0 4.5V-4M0 1L-3.2-2.6M0 1L3.2-2.6" /></g>)}</svg>
/** The buttons at the end, side by side, with a trail of the bird above them. */
const End = ({ back, children }: { back?: (() => void) | undefined; children: ComponentChildren }) => <><Steps /><div class="duo">{back && <button class="btn sec" type="button" onClick={back}>Back</button>}{children}</div></>
/** The bird is there until there is a name. */
const Meet = ({ name, color, picture, id }: { name: string; color: string; picture?: string | undefined; id?: string }) => <div class="meet">{name.trim() ? <Mug p={{ name: name.trim(), color: color as Hue, picture, ...(id && { id }) }} /> : <span class="face who" data-f={color}><Logo size={58} /></span>}</div>

function Named({ title, text, name: was = '', color: first, label, back, save }: { title: string; text: string; name?: string; color: string; label: string; back?: () => void; save: (name: string, color: Hue) => Promise<unknown> }) {
  const [name, setName] = useState(was), [color, setColor] = useState(first as Hue), { send, busy, setError, alert } = useForm()
  return (
    <form onSubmit={(e) => { e.preventDefault(); if (!name.trim()) return setError('Enter your name.'); send(() => save(name.trim(), color)) }}>
      <Meet name={name} color={color} /><div><h1>{title}</h1><p class="hint big">{text}</p></div>
      <div><label class="l" for="wn">Name</label><input class="field" id="wn" autocomplete="given-name" maxLength={80} ref={focus} value={name} onInput={(e) => setName(e.currentTarget.value)} /></div>
      <Hues value={color} pick={setColor} />
      {alert}
      <End back={back}><button class="btn" type="submit" {...saving(busy)}>{label}</button></End>
    </form>
  )
}

const seen = 'Others see this next to what you change.'
/** Asked once: Boardie didn’t need it before. */
function YourName({ id, color = session.value.person?.color ?? 'blue' }: { id?: string; color?: string }) {
  return <Named title="What’s your name?" text={session.value.hadBoards ? 'Boardie can now be used by several people. All your boards are still yours, and nobody else sees them until you share them.' : seen} color={color} label={session.value.askLocal ? 'Continue' : 'Open your boards'}
    save={async (name, color) => { if (id) await call('POST', `/people/${id}/pick`); await call('PATCH', '/me', { name, color }); await onward() }} />
}

function Who() {
  const all = session.value.people ?? [], [at, go] = useState(''), { send, busy, alert } = useForm(), back = () => go('')
  const one = all[0], person = all.find((p) => p.id === at)
  if (all.length === 1 && !one!.named && !one!.locked) return <YourName id={one!.id} color={one!.color} />
  if (at === 'new') return <Named title="Nice to meet you" text={seen} color={hues.find((c) => !all.some((p) => p.color === c)) ?? 'blue'} label="Continue" back={back} save={async (name, color) => { await call('POST', '/people', { name, color }); await onward() }} />
  if (person) return <Enter p={person} back={back} />
  return (
    <section class="asks">
      <Bird /><div><h1>Who are you?</h1><p class="hint big">This device will remember it.</p></div>
      <div class="people">
        {all.map((p) => <button key={p.id} type="button" disabled={busy} onClick={() => p.locked ? go(p.id) : send(async () => { await call('POST', `/people/${p.id}/pick`); await onward() })}><i><Mug p={p} />{p.locked && <span class="lock"><Locked label="Needs a password" /></span>}</i>{p.name}</button>)}
        <button type="button" disabled={busy} onClick={() => go('new')}><i><span class="face plus"><New /></span></i>Someone new</button>
      </div>
      {alert}
    </section>
  )
}

/** Somebody who has to show that it is them. */
function Enter({ p, back }: { p: NonNullable<Session['people']>[number]; back: () => void }) {
  const [password, setPassword] = useState(''), [forgot, setForgot] = useState(false), { send, busy, alert } = useForm(), { send: start, alert: other } = useForm()
  if (forgot) return <Forgot back={() => setForgot(false)} />
  const face = <><Meet {...p} /><h1>Hi {p.name}</h1></>
  if (p.oidc) return <section>{face}{other}{!session.value.oidcName && <NoProvider />}<End back={back}>{session.value.oidcName && <Provider kind="btn" send={start} />}</End></section>
  return (
    <form onSubmit={(e) => { e.preventDefault(); send(async () => { await call('POST', `/people/${p.id}/pick`, { password }); await onward() }) }}>
      {face}
      <Password value={password} set={setPassword} first />
      {alert}
      <End back={back}><button class="btn" type="submit" {...saving(busy)}>Continue</button></End>
      <button class="link" type="button" onClick={() => setForgot(true)}>Forgot your password?</button>
    </form>
  )
}

/** Somebody this browser remembers, now that everyone has to sign in. */
function Returning({ other }: { other: () => void }) {
  const { known, oidcName } = session.value, p = known!, [email, setEmail] = useState(''), [password, setPassword] = useState('')
  const { send, busy, setError, alert } = useForm()
  useEffect(() => { if (new URLSearchParams(location.search).get('oidc')) setError(`Signing in with ${oidcName} didn’t work. Try again.`) }, [])
  return (
    <form onSubmit={(e) => { e.preventDefault(); send(() => call('PUT', '/password', { email, password }).then(next)) }}>
      <Meet {...p} /><div><h1>Hi {p.name}</h1><p class="hint big">Everyone signs in here now. Add an email and password to go on.</p></div>
      {p.trusted ? <>
        <Email value={email} set={setEmail} first />
        <Password value={password} set={setPassword} fresh />
        {alert}
        <button class="btn" type="submit" {...saving(busy)}>Continue</button>
        {oidcName && <Provider kind="btn sec" send={send} body={{ link: true }} />}
      </> : <Vouch />}
      <button class="link" type="button" onClick={other}>Sign in as somebody else</button>
    </form>
  )
}

const SignOut = () => <button class="link" type="button" onClick={async () => { await call('DELETE', '/session'); location.assign('/') }}>Sign out</button>

/** What people agree to, on a server that has terms. */
const Agree = ({ on, set }: { on: boolean; set: (on: boolean) => void }) => {
  const { terms } = session.value
  return terms ? <label class="pickone"><input class="check" type="checkbox" checked={on} onChange={(e) => set(e.currentTarget.checked)} /><span><span>I agree to the <a href={terms.url} target="_blank" rel="noreferrer">terms of use</a></span><span class="hint">The <a href={terms.privacy} target="_blank" rel="noreferrer">privacy policy</a> says what is kept about you.</span></span></label> : null
}
const mustAgree = 'Agree to the terms of use to go on.'

/** Asked again when they change. */
function NewTerms() {
  const [on, set] = useState(false), [leaves, setLeaves] = useState(false), { send, busy, setError, alert } = useForm(), { terms } = session.value
  if (leaves) return <section><Bird /><h1>Delete your account</h1><Delete close={() => setLeaves(false)} /><button class="link" type="button" onClick={() => setLeaves(false)}>Back</button></section>
  return (
    <form onSubmit={(e) => { e.preventDefault(); if (!on) return setError(mustAgree); send(() => call('POST', '/me/terms', { version: terms!.version }).then(onward)) }}>
      <Bird /><div><h1>The terms have changed</h1><p class="hint big">Read the new ones before you go on. Your boards are still here.</p></div>
      <Agree on={on} set={set} />
      {alert}
      <button class="btn" type="submit" {...saving(busy)}>Continue</button>
      <div class="more"><p class="hint">If you don’t agree, you can take your data with you and delete your account.</p><div class="acts wraps"><Download all /><button class="btn sm sec bad" type="button" onClick={() => setLeaves(true)}>Delete your account</button></div></div>
      <SignOut />
    </form>
  )
}

const inviteCode = () => location.pathname.split('/')[2] ?? ''
const Gone = () => <section><Bird /><h1>This link doesn’t work any more</h1><p>An invite works once, for 7 days. Ask for a new one.</p><a class="btn" data-plain href="/">Open Boardie</a></section>

/** Where the small link in the email of an invite leads. */
function Decline() {
  const path = '/invites/' + encodeURIComponent(inviteCode()), [ask, setAsk] = useState<Invited | null>(null), [done, setDone] = useState(false), { send, alert } = useForm()
  useEffect(() => { send(async () => setAsk(await get<Invited>(path))) }, [])
  if (!ask) return alert ? <Gone /> : <Wait />
  if (done) return <section><Bird /><div><h1>{ask.by ? 'You said no' : 'You gave up your spot'}</h1><p class="hint big">Your email address is deleted. You can close this page.</p></div></section>
  return (
    <section>
      <Bird /><div><h1>{ask.by ? `Say no to ${ask.by}?` : 'Give up your spot?'}</h1><p class="hint big">Your invitation stops working, and your email address is deleted.</p></div>
      {alert}
      <End back={() => location.assign(location.pathname)}><Act class="btn" act={() => send(async () => { await call('DELETE', path); setDone(true) })}>{ask.by ? 'Say no' : 'Give up my spot'}</Act></End>
    </section>
  )
}

/** Whoever runs a server for several teams can pause one. */
const Paused = () => (
  <section>
    <Bird /><h1>Your team is paused</h1>
    <p>Nobody on your team can open your boards for now, and your agents and scripts have stopped. Nothing was deleted.</p>
    {session.value.paused!.message && <p class="addr words">{session.value.paused!.message}</p>}
    <Download all />
    <SignOut />
  </section>
)

/** Where the link of an invite leads. */
function Join() {
  const code = inviteCode(), { oidcName, terms } = session.value
  const [ask, setAsk] = useState<Invited | null>(null), [name, setName] = useState(''), [email, setEmail] = useState(''), [password, setPassword] = useState(''), [sent, setSent] = useState(false), [emailCode, setCode] = useState(''), [agrees, setAgrees] = useState(!terms)
  const { send, busy, setError, alert } = useForm(), { send: start, alert: other } = useForm()
  const join = async (body: object, emailCode?: string) => {
    try {
      if ((await call<Confirming>('POST', `/invites/${encodeURIComponent(code)}/join`, { ...body, emailCode, terms: terms?.version })).data.emailed) { setCode(''); setSent(true); return true }
    } catch (e) {
      if (emailCode && wrongCode(e)) { setCode(emailCode); setSent(true) }
      throw e
    }
    next()
    return true
  }
  const submit = (emailCode?: string) => send(() => join({ name: name.trim(), email, password }, emailCode)), link = useLink(sent, email, submit, next)
  useEffect(() => {
    if (link.email) setEmail(link.email)
    const failed = new URLSearchParams(location.search).get('oidc')
    send(async () => { const { data } = await call<Invited>('GET', '/invites/' + encodeURIComponent(code)); setAsk(data); setName(data.name); if (!link.email && data.email) setEmail(data.email); return true }).then((ok) => { if (ok && failed) setError(failed === 'taken' ? `This ${oidcName} account is already connected to somebody else here.` : `Signing in with ${oidcName} didn’t work. Try again.`) })
  }, [])
  if (link.waiting) return <Wait />
  if (!ask) return alert ? <Gone /> : <Wait />
  // The first person of a team joins nobody.
  const title = ask.by ? `Join ${ask.by}’s ${session.value.teams ? 'team' : 'Boardie'}` : 'Set up your boards', text = ask.by ? 'You get your own boards, and see the ones that are shared with you.' : 'Choose how you sign in. You can invite others later.'
  if (!ask.needsPassword) return <Named title={title} text={text} name={ask.name} color={ask.color} label="Join" save={(name, color) => join({ name, color })} />
  const label = ask.by ? 'Join' : 'Continue'
  // Only where several teams share a server.
  if (sent) return (
    <form onSubmit={(e) => { e.preventDefault(); if (!emailCode.trim()) return setError(typeCode); submit(emailCode) }}>
      <Meet name={name} color={ask.color} /><div><h1>Check your email</h1><p class="hint big">{codeSent(email)}</p></div>
      <EmailCode value={emailCode} set={setCode} again={() => submit()} />
      {alert}
      <End back={() => { setSent(false); setError('') }}><button class="btn" type="submit" {...saving(busy)}>{label}</button></End>
    </form>
  )
  return (
    <form onSubmit={(e) => { e.preventDefault(); if (!agrees) return setError(mustAgree); submit(link.codeFor(email)) }}>
      <Meet name={name} color={ask.color} /><div><h1>{title}</h1><p class="hint big">{link.code ? chooseAgain : text}</p></div>
      <div><label class="l" for="wn">Name</label><input class="field" id="wn" autocomplete="given-name" maxLength={80} ref={ask.name ? undefined : focus} value={name} onInput={(e) => setName(e.currentTarget.value)} /></div>
      <Email value={email} set={setEmail} first={!link.code && !ask.email && !!ask.name} />
      <Password value={password} set={setPassword} fresh first={!!link.code || !!ask.email && !!ask.name} />
      <Agree on={agrees} set={setAgrees} />
      {alert || other}
      <End><button class="btn" type="submit" {...saving(busy)}>{label}</button></End>
      {oidcName && <Provider kind="btn sec" send={async (fn) => { if (agrees) return start(fn); setError(mustAgree) }} body={{ invite: code, name: name.trim(), terms: terms?.version }} />}
    </form>
  )
}

function SignIn() {
  const s = session.value
  const [email, setEmail] = useState(''), [password, setPassword] = useState(''), [forgot, setForgot] = useState(false)
  const { send, busy, setError, alert } = useForm(), { send: start, alert: other } = useForm()
  useEffect(() => {
    const e = new URLSearchParams(location.search).get('oidc')
    if (e) setError(e === 'not-linked' ? `This ${s.oidcName} account isn’t connected to anyone here.${s.noPassword ? '' : ' To use it, sign in with your password and connect it in settings.'}` : `Signing in with ${s.oidcName} didn’t work. Try again.`)
  }, [])
  const provider = (kind: string) => s.oidcLinked && <Provider kind={kind} send={start} />
  if (s.noPassword && s.oidcLinked) return (
    <section>
      <Bird /><h1>Sign in</h1>
      {alert || other}
      {provider('btn')}
      <NoProvider />
    </section>
  )
  if (s.noPassword) return (
    <section>
      <Bird /><h1>Open this from your local network</h1>
      <p>Nobody here has a password, so nobody can sign in from a public network. On your local network you can get in without one, and add an email and password in settings.</p>
      {alert}
      <p class="hint">If you are on that network and still see this, run this on the server for a link to choose a password:</p>
      <p class="addr">boardie reset-password</p>
    </section>
  )
  if (forgot) return <Forgot back={() => setForgot(false)} />
  return (
    <form onSubmit={async (e) => {
      e.preventDefault()
      if (!email.includes('@') || !password) return setError('Enter your email and password.')
      if (await send(() => call('POST', '/session', { email, password }))) next()
    }}>
      <Bird /><h1>Sign in</h1>
      <Email value={email} set={setEmail} first />
      <Password value={password} set={setPassword} />
      {alert || other}
      <button class="btn" type="submit" {...saving(busy)}>Sign in</button>
      {provider('btn sec')}
      <button class="link" type="button" onClick={() => setForgot(true)}>Forgot your password?</button>
    </form>
  )
}

function Reset() {
  // What was done is also kept for a reload, which follows when this browser was signed in.
  const [token] = useState(() => location.hash.slice(1)), [first] = useState(() => location.search.startsWith('?new')), [email, setEmail] = useState(''), [password, setPassword] = useState(''), [pause, setPause] = useState(false), [done, setDone] = useState<string>(history.state?.reset)
  const { send, busy, alert } = useForm()
  if (done || !token) return <section><Bird /><h1>{done ? 'Password changed' : 'This link is incomplete'}</h1><p>{!done ? 'Open the whole link, or ask for a new one.' : done === 'paused' ? 'Your agents and scripts are paused. Sign in with your new password to check them, and to resume those you trust.' : 'Sign in with your new password. Agents and scripts still have access. You can check them in settings.'}</p><a class="btn" data-plain href={done === 'paused' ? '/sign-in?next=/settings/agents' : '/sign-in'}>Sign in</a></section>
  return (
    <form onSubmit={async (e) => { e.preventDefault(); if (await send(() => call('POST', '/password/reset', { token, password, pauseAgents: pause, ...(first && { email }) }))) { const did = pause ? 'paused' : 'kept'; history.replaceState({ reset: did }, '', '/reset'); setDone(did) } }}>
      <Bird /><h1>Choose a new password</h1>
      {first && <Email value={email} set={setEmail} first />}
      <Password label="New password" value={password} set={setPassword} fresh first={!first} hint=" You’ll be signed out everywhere." />
      <Tick on={pause} set={setPause} label="Pause all agents and scripts" hint="Do this if someone else may have gotten in. You can resume them in settings." />
      {alert}
      <button class="btn" type="submit" {...saving(busy)}>Save password</button>
    </form>
  )
}

/** An agent that asked to connect. */
function Approve() {
  const query = new URLSearchParams(location.search), id = query.get('request') ?? '', wrong = query.get('wrong') === 'address'
  const [ask, setAsk] = useState<Asking | null>(null), [name, setName] = useState(''), [reads, setReads] = useState(false), [others, setOthers] = useState<Agent[]>([])
  const { send, busy, alert } = useForm()
  const same = others.find((a) => a.name.toLowerCase() === name.trim().replace(/\s+/g, ' ').toLowerCase())
  useEffect(() => { if (wrong) return; call<Agent[]>('GET', '/agents').then((r) => setOthers(r.data), () => {}); send(async () => { const { data } = await call<Asking>('GET', '/approvals/' + encodeURIComponent(id)); setAsk(data); setName(data.name); setReads(data.readOnly) }) }, [])
  const answer = async (approve: boolean) => approve && same ? document.getElementById('an')!.focus() : send(async () => { location.assign((await call<{ url: string }>('POST', '/approvals/' + encodeURIComponent(id), { approve, name, readOnly: reads })).data.url) })
  if (wrong) return <section><Bird /><h1>Your agent has the wrong address</h1><p>Change the address of Boardie in your agent’s settings to this, then connect again.</p><Code text={location.origin + '/mcp'} /><a class="btn" data-plain href="/">Open your boards</a></section>
  if (!ask) return alert ? <section><Bird /><h1>This request has expired</h1><p>Go back to your agent and connect again.</p><a class="btn" data-plain href="/">Open your boards</a></section> : <Wait />
  return (
    <section>
      <div class="pair" aria-hidden="true"><i><Terminal /></i><Joined /><Logo size={52} /></div>
      <h1>Connect {name.trim() || 'this agent'} to your boards?</h1>
      <p>You can change its access or disconnect it at any time in settings.</p>
      <p class="hint">After this you go back to <strong>{ask.site}</strong>. Only connect it if you just asked for this.</p>
      <Access reads={reads} set={setReads} />
      <div><label class="l" for="an">Name</label><input class="field" id="an" maxLength={80} value={name} onInput={(e) => setName(e.currentTarget.value)} /><p class="hint" style="margin-top:6px">{shownWhere(reads)}</p></div>
      {same ? <div><p role="alert" class="alert">Another connection is already called “{same.name}”. Choose another name.</p><p class="hint">{about(same)}<br />{active(same)}</p></div> : alert}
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
