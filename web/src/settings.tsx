import { CircleUserRound, Contrast, Eye, ImageUp, Palette, Pause, Pencil, Play, RefreshCw, SquareTerminal, UserRound, Users } from 'lucide'
import { Fragment, type ComponentChildren } from 'preact'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { ApiError, call, get } from './api'
import { Page } from './bar'
import { canInvite } from './beta'
import { Menu } from './cardmenu'
import { Choose } from './choose'
import { harnesses, skill, skillRef, type Step } from './harnesses'
import { letters, setLetters } from './keyboard'
import { Farewell } from './leaving'
import { leave, Out, Switch } from './me'
import { About, apple, install, offer, title } from './install'
import { go } from './router'
import { canEdit, loadAgents, loadPeople, online, problem, run, session, setMe, shownAgents, shownPeople, track } from './store'
import { seasonal, setSeasonal } from './seasons'
import { setTheme, theme, type Theme } from './theme'
import { copy, toast } from './toast'
import type { Agent, Ask, Confirming, Invite, Me, PersonRef, Session, SignInSettings, Somebody, Updates } from './types'
import { logos, pictures } from './faces'
import { Act, Down, Edit, Face, focus, icon, later, list, Mug, Opener, plural, Pop, question, saving, State, useLeave, Wait, when, Seg, Join } from './ui'

// The sign-in page uses parts of this file, and doesn't need this one.
const Markdown = later(() => import('./rest').then((m) => m.Markdown))
const parts = [['', 'You', icon(UserRound, 18)], ['people', 'People', icon(Users, 18)], ['agents', 'Agents and scripts', icon(SquareTerminal, 18)], ['appearance', 'Appearance', icon(Contrast, 18)], ['updates', 'Updates', icon(RefreshCw, 18)]] as const

const inView = (tab: HTMLElement | null) => tab?.scrollIntoView({ block: 'nearest', inline: 'center' })

export function SettingsScreen({ tab }: { tab: string }) {
  // Who else uses this Boardie, and its updates, are only for the owner, unless everybody can invite people. With several teams, no team updates it.
  const { person, teams, invitesEach } = session.value, mine = parts.filter(([x]) => (person!.owner || x !== 'people' && x !== 'updates' || x === 'people' && invitesEach) && !(teams && x === 'updates'))
  const [id, title, Icon] = mine.find(([x]) => x === tab) ?? mine[0]!
  return (
    <Page><div class="wrap set">
      <h1>Settings</h1>
      <nav class="tabs" aria-label="Settings">{mine.map(([x, label, I]) => <a key={x} class="tab" ref={id === x ? inView : undefined} aria-current={id === x ? 'page' : undefined} href={'/settings' + (x && '/' + x)}><I />{label}</a>)}</nav>
      <section class="sheet" key={id} aria-labelledby="part">
        <div class="sect"><Icon /><h2 id="part">{title}</h2></div><div class="in">{id === 'updates' ? <News /> : id === 'appearance' ? <Appearance /> : id === 'agents' ? <Agents /> : id === 'people' ? <People /> : <You />}</div>
      </section>
      <p class="foot"><a data-plain href="/api">API<span class="room"> reference</span></a><a data-plain href="/source.tar.gz">Source code</a><Version /></p>
    </div></Page>
  )
}

/** 0.1.1+3 is three changes after 0.1.1. */
const spoken = (v: string) => v.replace(/\+(\d+)$/, (_, n) => ` + ${plural(+n, 'change')}`)
function Version() {
  const { version, commit } = session.value
  return <span>{version === 'dev' ? 'Built from source' : <><span class={version.includes('+') ? 'room' : ''}>Version </span>{spoken(version)}</>}{commit && <> (<a href={`${repo}/commit/${commit}`} target="_blank" rel="noreferrer">{commit.slice(0, 7)}</a>)</>}</span>
}

/** A form or steps that open in place. When asked for, it scrolls into view once it has slid out. Escape closes it, and so does leaving it empty when `leave` is given. */
export function Box({ asked = true, close, leave, children }: { asked?: boolean; close?: () => void; leave?: () => void; children: ComponentChildren }) {
  const ref = useLeave<HTMLDivElement>(leave ?? (() => {}))
  useEffect(() => {
    const el = ref.current!, slides = el.getAnimations()
    if (asked) Promise.allSettled(slides.map((a) => a.finished)).then(() => { if (el.isConnected && !el.inert) el.scrollIntoView({ block: 'nearest', behavior: slides.length ? 'smooth' : 'auto' }) })
  }, [])
  return <div class="box" ref={ref} onKeyDown={(e) => { if (e.key === 'Escape' && close) { e.preventDefault(); close() } }}>{children}</div>
}

/* Agents and scripts */

const kinds = [{ id: 'full', label: 'Full access', name: 'Full access', icon: icon(Pencil, 14) }, { id: 'read', label: 'Read-only', name: 'Read-only', icon: icon(Eye, 14) }] as const
/** What a new agent or script may do. */
export const Access = ({ reads, set }: { reads: boolean; set: (reads: boolean) => void }) => (
  <div><p class="l">Access</p><Seg label="Access" options={kinds.map(({ id, label }) => ({ id, label }))} value={reads ? 'read' : 'full'} pick={(id) => set(id === 'read')} /><p class="hint under" aria-live="polite">{reads ? 'It can see everything that you can see, and change nothing.' : 'On each board, it can see, change, and delete what you can.'}</p></div>
)
/** Where the name of an agent or script shows. */
export const shownWhere = (reads: boolean) => reads ? 'Shown in your settings.' : 'Shown next to every change it makes.'

function Agents() {
  const all = shownAgents.value
  // Undefined until something was opened or closed: with nothing connected, the steps are open.
  const [open, setOpen] = useState<'connect' | 'key' | null>()
  // Only what was asked for gets the focus. While a new key shows, just its Done button closes it.
  const [asked, setAsked] = useState(false), [made, setMade] = useState(false)
  const connect = useRef<HTMLButtonElement>(null), key = useRef<HTMLButtonElement>(null)
  useEffect(() => { loadAgents().catch(() => { problem.value = 'The list couldn’t be loaded. Try again.' }) }, [])
  const none = all?.length === 0, box = open === undefined ? none ? 'connect' : null : open
  // They stay when the first one connects, as there may be more to do, and open when the last one goes.
  useEffect(() => { if (none && !box) setAsked(false); if (none) setOpen((o) => o ?? 'connect') }, [none])
  const show = (b: 'connect' | 'key' | null) => { setAsked(!!b); setMade(false); setOpen(b) }
  // Focus can only go back once the buttons are on again.
  const back = useRef<HTMLElement | null>(null)
  useLayoutEffect(() => { back.current?.focus(); back.current = null })
  const close = () => { back.current = (box === 'key' ? key : connect).current; show(null) }
  if (!all) return <Wait />
  return (
    <>
      <p class="soft">Connect your AI agents and scripts. On each board, they can do what you can do there, unless you make them read-only. Other people see them as yours.</p>
      {none && <p>Nothing is connected yet.</p>}
      <div class="acts wraps">
        <Opener open={box === 'connect'} button={connect} disabled={made} onClick={() => show(box === 'connect' ? null : 'connect')}>Connect an agent</Opener>
        <Opener open={box === 'key' && !made} class="sec" button={key} disabled={made} onClick={() => show(box === 'key' ? null : 'key')}>Create a key</Opener>
      </div>
      {box === 'connect' && <Connect key="connect" asked={asked} close={close} done={!none} makeKey={() => show('key')} />}
      {box === 'key' && <AddKey key="key" close={close} leave={() => setOpen((o) => o === 'key' ? null : o)} made={() => setMade(true)} />}
      {!none && <div class="rows">{all.map((a) => <AgentLine key={a.id} a={a} />)}</div>}
    </>
  )
}

function Connect({ asked, close, done, makeKey }: { asked: boolean; close: () => void; done: boolean; makeKey: () => void }) {
  const [id, pick] = useState(harnesses[0]!.id), [cli, setCli] = useState(false)
  const h = harnesses.find((x) => x.id === id)!
  return (
    <Box asked={asked} close={close}>
      <div><p class="l">Which agent do you use?</p><Choose label="Which agent do you use?" take={asked} value={id} options={harnesses} pick={pick} /></div>
      {h.steps(location.origin).map((s) => <CodeStep key={id + s.code} s={s} />)}
      {h.note && <p class="hint">{h.note}</p>}
      <div><button class="opener" aria-expanded={cli} onClick={() => setCli(!cli)}><Down />Or use the command line</button>{cli && <div class="also">
        <p>For agents that work in a shell. <a href="https://github.com/ubermuda/boardie/blob/main/docs/cli.md#install" target="_blank" rel="noopener">Install the command</a> first.</p>
        <CodeStep key={'login'} s={{ say: 'Sign in. Your browser opens, and you approve it there.', code: 'boardie login ' + location.origin }} />
        <CodeStep key={'skill' + id} s={skill(id, skillRef(session.value))} />
      </div>}</div>
      <div class="acts wraps">{done && <button class="btn sec" onClick={close}>Done</button>}<button class="link soft" onClick={makeKey}>For scripts, and agents that can’t sign in: create a key</button></div>
    </Box>
  )
}

const CodeStep = ({ s }: { s: Step }) => <div><p>{s.say}</p><Code text={s.code} /></div>

/** Something to copy. A command breaks between words, or after a slash when one word is wider than the box. The rest of a long line is indented. */
export function Code({ text, first }: { text: string; first?: boolean }) {
  const [copied, setCopied] = useState(false), code = useRef<HTMLPreElement>(null)
  const blocked = () => { getSelection()?.selectAllChildren(code.current!); toast('Copying was blocked. The text is selected, so you can copy it yourself.', 'problem') }
  const take = () => copy(text).then(() => { setCopied(true); setTimeout(() => setCopied(false), 2000) }, blocked)
  return (
    <div class="code"><pre ref={code} tabIndex={0}>{text.split('\n').map((line, i) => <div key={i}>{line.match(/^\s+|\S+\s*/g)?.map((word, j) => <span key={j}>{word.split(/(?<=[^/]\/)(?=[^/])/).map((bit, k) => <Fragment key={k}>{k > 0 && <wbr />}{bit}</Fragment>)}</span>)}</div>)}</pre>
      <button class="btn sm sec" ref={first ? focus : undefined} onClick={take}>{copied ? 'Copied' : 'Copy'}</button></div>
  )
}

export const active = (a: { lastActiveAt?: string | undefined }) => a.lastActiveAt ? 'Last active: ' + when(a.lastActiveAt).replace(/^./, (c) => c.toLowerCase()) : 'Not used yet'
export const about = (a: Agent) => a.kind === 'key' ? `Uses a key ending in ${a.keyEnding}` : 'Approved in the browser'

const intoView = (el: HTMLElement | null) => el?.parentElement!.scrollIntoView({ block: 'nearest' })

function FaceButton({ a, name }: { a: Agent; name: string }) {
  const [open, setOpen] = useState(false), button = useRef<HTMLButtonElement>(null)
  const pick = (icon: Agent['icon']) => { setOpen(false); button.current?.focus(); if (icon !== a.icon) run('PATCH', '/agents/' + a.id, { icon }, a.id) }
  // An app without a logo here shows its letter.
  const now = a.icon && (logos[a.icon] ?? pictures[a.icon]) ? a.icon : 'letter'
  const Choice = ({ id, label }: { id: string; label: string }) => <button class="pick" aria-label={label} data-tip={label} aria-pressed={id === now} onClick={() => pick(id as Agent['icon'])}><Face name={name} color={a.color} icon={id} /></button>
  return (
    <div class="faces">
      <button class="pick" ref={button} data-tip="Change the icon" aria-label={`Icon of ${name}`} aria-expanded={open} onClick={() => setOpen(!open)}><Face name={name} color={a.color} icon={a.icon} /></button>
      {open && <Pop close={() => setOpen(false)}>
        <p class="lab">Icon</p>
        <div class="grid" ref={intoView}><Choice id="letter" label="First letter" />{[logos, pictures].flatMap(Object.entries).map(([id, x]) => <Choice key={id} id={id} label={x.name} />)}</div>
      </Pop>}
    </div>
  )
}

const Stop = icon(Pause), Go = icon(Play)

function AgentLine({ a }: { a: Agent }) {
  const [draft, setDraft] = useState<string | null>(null), [error, setError] = useState('')
  // The new name shows at once, until the server's answer is here.
  const [sent, setSent] = useState('')
  const at = useRef(1e4), byKey = useRef(false), button = useRef<HTMLButtonElement>(null), left = useRef(false)
  useEffect(() => setSent(''), [a.name])
  // So does another access, and pausing.
  const [mine, setMine] = useState<Partial<Agent>>({}), { readOnly, paused } = { ...a, ...mine }
  useEffect(() => setMine({}), [a])
  const set = async (v: Partial<Agent>) => { if (!canEdit()) return; setMine(v); if (!await run('PATCH', '/agents/' + a.id, v, a.id)) setMine({}) }
  useEffect(() => { if (draft === null && byKey.current) { byKey.current = false; button.current?.focus() } }, [draft])
  const name = sent || a.name
  const start = (el: HTMLInputElement | null) => { if (el && !el.dataset.met && (!error || document.activeElement === document.body)) { focus(el); el.setSelectionRange(at.current, at.current) } }
  const edit = (e: MouseEvent) => {
    if (!canEdit()) return
    // The cursor goes where the click was, or to the end for the keyboard.
    const spot = e.detail ? document.caretPositionFromPoint?.(e.clientX, e.clientY) : null
    at.current = spot?.offsetNode.nodeType === Node.TEXT_NODE ? spot.offset : 1e4
    left.current = false
    setDraft(name)
  }
  const stop = () => { left.current = true; setDraft(null); setError('') }
  const save = async () => {
    if (left.current) return
    const v = draft!.trim()
    stop()
    if (!v || v === name || !canEdit()) return
    setSent(v)
    const work = call('PATCH', '/agents/' + a.id, { name: v }).then(() => '', (e) => e instanceof ApiError ? e.message : 'The server can’t be reached. Try again.')
    track([a.id], work.then((e) => !e))
    const failed = await work
    if (failed) { left.current = false; at.current = 1e4; setSent(''); setError(failed); setDraft(v) }
  }
  const cut = () => { question.value = { title: `Disconnect ${name}?`, text: 'It will lose access right away. Its past changes and comments will stay.', label: 'Disconnect', wait: true, yes: async () => { if (await run('DELETE', '/agents/' + a.id)) toast(`${name} is disconnected`, 'done') } } }
  return (
    <div class={paused ? 'row agent paused' : 'row agent'}><FaceButton a={a} name={name} /><div class="mid">
      {draft !== null ? <input class="nm" aria-label="Name" aria-invalid={!!error} ref={start} maxLength={80} autocomplete="off" value={draft} onInput={(e) => setDraft(e.currentTarget.value)} onBlur={save}
        onKeyDown={(e) => { if (e.key === 'Enter' && !e.isComposing) { e.preventDefault(); byKey.current = true; save() } if (e.key === 'Escape') { e.preventDefault(); byKey.current = true; stop() } }} />
        : <><button class="nm" ref={button} data-tip="Click to rename" onClick={edit}>{name}</button><State id={a.id} /></>}
      {error ? <p role="alert" class="alert">{error}</p> : <div class="hint has">{paused && <span class="strong">Paused</span>}<Choose plain label={`Access of ${name}`} value={readOnly ? 'read' : 'full'} options={[...kinds]} pick={(id) => set({ readOnly: id === 'read' })} /><span>{about(a)}</span></div>}<p class="hint">{active(a)}</p></div>
      <div class="acts"><button class="btn sm sec" aria-label={`${paused ? 'Resume' : 'Pause'} ${name}`} onClick={() => set({ paused: !paused })}>{paused ? <Go /> : <Stop />}{paused ? 'Resume' : 'Pause'}</button>
      <button class="btn sm sec" onClick={cut}>Disconnect</button></div>
    </div>
  )
}

export const Email = ({ value, set, first }: { value: string; set: (v: string) => void; first?: boolean }) => <div><label class="l" for="ie">Email</label><input class="field" id="ie" type="email" autocomplete="username" ref={first ? focus : undefined} value={value} onInput={(e) => set(e.currentTarget.value)} /></div>
export const Password = ({ value, set, fresh, first, id = 'ip', label = 'Password', hint = '' }: { value: string; set: (v: string) => void; /** One to choose. */ fresh?: boolean; first?: boolean; id?: string; label?: string; hint?: string }) => <div><label class="l" for={id}>{label}</label><input class="field" id={id} type="password" autocomplete={fresh ? 'new-password' : 'current-password'} ref={first ? focus : undefined} value={value} onInput={(e) => set(e.currentTarget.value)} />{fresh && <p class="hint under">At least 10 characters.{hint}</p>}</div>

/** The code that was sent to an email address, before that address counts. */
export function EmailCode({ value, set, again }: { value: string; set: (v: string) => void; again: () => Promise<unknown> }) {
  const [sent, setSent] = useState(false)
  return <div><label class="l" for="ic">Code</label><input class="field digits" id="ic" inputMode="numeric" autocomplete="one-time-code" maxLength={12} ref={focus} value={value} onInput={(e) => set(e.currentTarget.value)} /><p class="hint under" role="status">{sent ? 'It was sent again.' : 'It can take a minute, and may be in your spam.'} <button class="link" type="button" onClick={async () => { setSent(false); if (await again()) setSent(true) }}>Send it again</button></p></div>
}

/** What the link in that email says. */
export const linked = () => { const q = new URLSearchParams(location.hash.slice(1)); return { code: q.get('code') ?? '', email: q.get('email') ?? '' } }
/** On its own, because the form may be gone by then. */
const tell = (what: object) => { const tabs = new BroadcastChannel('email'); tabs.postMessage(what); tabs.close() }
const same = (a: string, b: string) => a.trim().toLowerCase() === b.trim().toLowerCase()

/** That link opens another tab. The one with the form goes on with what was typed there, and tells the new one, which is `done` then.
 *  Without it, such as in another browser, the new one asks again: only whoever opens the link may choose the password.
 *  Returns what the link says, and whether it still waits for the other tab. */
export function useLink(sent: boolean, email: string, go: (code: string) => Promise<boolean | undefined>, done: () => void) {
  const [link] = useState(linked), [waiting, wait] = useState(!!link.code), now = useRef({ sent, email, go })
  now.current = { sent, email, go }
  useEffect(() => {
    const tabs = new BroadcastChannel('email'), alone = link.code && setTimeout(() => wait(false), 700)
    tabs.onmessage = async ({ data }) => {
      const { sent, email, go } = now.current
      if (data.code && sent && same(data.email, email)) { tell({ mine: true }); tell({ ok: !!await go(data.code) }) }
      else if (!alone) return
      else if (data.mine) clearTimeout(alone)
      else if (data.ok) done()
      else if (data.ok === false) wait(false)
    }
    if (alone) tabs.postMessage(link)
    return () => { tabs.close(); if (alone) clearTimeout(alone) }
  }, [])
  /** The code of a link counts for its own address only. */
  return { ...link, waiting, codeFor: (email: string) => link.code && same(link.email, email) ? link.code : undefined }
}
export const wrongCode = (e: unknown) => e instanceof ApiError && e.status === 403
export const chooseAgain = 'To finish here, choose your password again.'
export const typeCode = 'Type the code from the email.', codeSent = (email: string) => <>Open the link that was sent to <strong>{email.trim()}</strong>, or type its code here.</>

export function useForm() {
  const [error, setError] = useState(''), [busy, setBusy] = useState(false)
  const send = async <T,>(fn: () => Promise<T>): Promise<T | undefined> => {
    if (busy) return
    if (!online.value) { setError('You’re offline. Try again once the connection is back.'); return }
    setBusy(true); setError('')
    try { return await fn() } catch (e) { setError(e instanceof ApiError ? e.message : 'The server can’t be reached. Try again.') } finally { setBusy(false) }
    return
  }
  return { send, busy, setError, alert: error && <p role="alert" class="alert">{error}</p> }
}

function AddKey({ close, leave, made }: { close: () => void; leave: () => void; made: () => void }) {
  const [name, setName] = useState(''), [reads, setReads] = useState(false), [key, setKey] = useState('')
  const { send, busy, alert } = useForm()
  const make = async (e: Event) => {
    e.preventDefault()
    const v = await send(() => call<{ key: string }>('POST', '/agents', { name, readOnly: reads }))
    if (v) { setKey(v.data.key); made() }
  }
  // Escape doesn't close this one, because the key can't be shown again.
  if (key) return (
    <Box key="made">
      <div><h3>Copy this key now</h3><p>You won’t be able to see it again.</p></div>
      <Code text={key} first />
      <p class="hint">Works with the <a data-plain target="_blank" href="/api">API</a> and MCP. Use a separate key for each agent or script, so you can tell them apart.</p>
      <div class="acts"><button class="btn" onClick={close}>Done</button></div>
    </Box>
  )
  return (
    <Box key="form" close={close} leave={leave}>
      <h3>Create a key</h3>
      <form class="stack" onSubmit={make}>
        <div><label class="l" for="ag">Name</label><input class="field" id="ag" ref={focus} maxLength={80} autocomplete="off" value={name} onInput={(e) => setName(e.currentTarget.value)} /><p class="hint under">{shownWhere(reads)} For example: Backup script.</p>{alert}</div>
        <Access reads={reads} set={setReads} />
        <div class="acts"><button class="btn" type="submit" {...saving(busy)}>Create key</button></div>
      </form>
    </Box>
  )
}

/* People */

const networks = [['ask', 'Ask everyone to sign in', 'As on any other network.'], ['skip', 'No sign-in', 'Anyone on your local network picks who they are, or adds themselves. Only people with a password have to enter it.']] as const
/** With `hidden`, no sign-in also counts visits as local that Docker hides, and says so. */
export function Networks({ value, pick, hidden }: { value: string; pick: (v: 'ask' | 'skip') => void; hidden?: boolean }) {
  return <>{networks.map(([id, label, text]) => <Option key={id} on={value === id} pick={() => pick(id)}><span class="strong">{label}{value === id && <State id="networks" />}</span><span class="hint">{hidden && id === 'skip' ? 'Anyone who can reach the app picks who they are, even from a public network, because Docker hides where visits come from.' : text}</span></Option>)}</>
}
const Option = ({ on, pick, children }: { on: boolean; pick: () => void; children: ComponentChildren }) => <button type="button" class="opt" aria-pressed={on} onClick={pick}><span class="dot" /><span>{children}</span></button>

const fromPublic = (hiddenIsLocal: boolean) => hiddenIsLocal ? 'Visits from a public network need sign-in, unless Docker hides where they come from.' : 'Visits from a public network always need sign-in.'
/** One thing to turn on or off. `id` is also what says that it is being saved. */
const Toggle = ({ class: c = 'row', id, label, hint, on, off, set }: { class?: string; id: string; label: string; hint: string; on: boolean; off?: boolean | undefined; set: (on: boolean) => void }) => (
  <div class={c}><div class="mid"><h3 id={id}>{label} <State id={id} /></h3><p class="hint">{hint}</p></div><button type="button" class="switch" role="switch" aria-checked={on} aria-labelledby={id} disabled={off} onClick={() => set(!on)}><span /></button></div>
)

/** For visits whose address Docker hides, once local ones don’t have to sign in. */
const HiddenVisits = ({ on, off, set }: { on: boolean; off?: boolean; set: (on: boolean) => void }) => (
  <Toggle class="also hid" id="hidden-visits" label="Count visits that Docker hides as local" hint="Docker hides where some visits come from. On a Mac it hides all of them. With this on, those get in without sign-in too. That includes visits from a public network, if the app can be reached from there." on={on} off={off} set={set} />
)

const why: Record<string, string> = {
  outside: 'This connection comes from a public network, so it always has to sign in.',
  hidden: 'Docker hides where this connection comes from, so it doesn’t count as local and has to sign in.',
  address: 'This isn’t the app’s own address, so it always has to sign in here.',
}

/** What the person can change about how they get in, and the owner about how everyone does. */
function useSignIn() {
  const [s, set] = useState<SignInSettings | null>(null)
  const load = () => call<SignInSettings>('GET', '/settings/sign-in').then((a) => set(a.data), () => { problem.value = 'The settings couldn’t be loaded. Try again.' })
  useEffect(() => { load() }, [])
  return { s, set, load }
}

function People() {
  const all = shownPeople.value, { s, set, load } = useSignIn(), { teams, invitesEach } = session.value
  const [inviting, setInviting] = useState<Made | 'form' | null>(null), opener = useRef<HTMLButtonElement>(null), [next, setNext] = useState<Partial<SignInSettings> | null>(null), [asking, setAsking] = useState(false)
  useEffect(() => { loadPeople().catch(() => { problem.value = 'The people couldn’t be loaded. Try again.' }) }, [])
  if (!s || !all) return <Wait />
  const closed = !s.email && !s.oidcLinked, close = () => { setInviting(null); opener.current?.focus() }
  const save = async (v: Partial<SignInSettings>, id: string) => {
    set((now) => ({ ...now!, ...v }))
    await run('PATCH', '/settings/sign-in', v, id)
    again()
  }
  const again = () => {
    load() // also whether this connection counts as local
    loadPeople().catch(() => {})
  }
  // The owner needs a way in first, and gets the form for it right there.
  const strict = (v: Partial<SignInSettings>, id: string) => { if (closed) setNext(v); else save(v, id) }
  const pick = (v: 'ask' | 'skip') => {
    setNext(null); setAsking(false)
    if (v === s.localSignIn) return
    if (v === 'skip') save({ localSignIn: v }, 'networks')
    else if (all.some((p) => without(p) && !p.owner)) setAsking(true)
    else ask()
  }
  const ask = () => { setAsking(false); strict({ localSignIn: 'ask' }, 'networks') }
  const hide = (on: boolean) => { setNext(null); (on ? save : strict)({ hiddenIsLocal: on }, 'hidden-visits') }
  return <>
    <p class="soft">{teams ? 'Everyone on your team' : 'Everyone who uses this Boardie'}. They see the boards they make, and the ones that are shared with them.{invitesEach && ` Each of you can invite ${invitesEach === 1 ? 'one person' : invitesEach + ' people'}.`}</p>
    {canInvite(all) && <div class="acts"><Opener open={inviting === 'form'} icon={Join} button={opener} disabled={!!inviting && inviting !== 'form'} onClick={() => setInviting(inviting ? null : 'form')}>Invite someone</Opener></div>}
    {inviting === 'form' && <InviteForm close={close} leave={() => setInviting((i) => i === 'form' ? null : i)} made={setInviting} />}
    {inviting && inviting !== 'form' && <Sent key={inviting.url ?? inviting.person.inviteUntil} invite={inviting} close={close} />}
    <Asks />
    <div class="rows">
      {all.map((p) => <PersonLine key={p.id} p={p} asks={s.localSignIn !== 'skip'} made={setInviting} />)}
      {!teams && <>{s.notLocal === 'proxy' && <div class="row"><p class="alert">Boardie doesn’t know the reverse proxy in front of it, so everyone behind it counts as one visitor and has to sign in. List its address in BOARDIE_TRUSTED_PROXIES, and have it send X-Forwarded-For.</p></div>}
      <div class="row"><div class="mid"><h3>On your local network</h3><p class="hint">{fromPublic(s.localSignIn === 'skip' && s.hiddenIsLocal)}{why[s.notLocal!] && <><br />{why[s.notLocal!]}</>}</p>
        <div class="opts"><Networks value={s.localSignIn === 'unset' ? 'ask' : s.localSignIn} pick={pick} /></div>
        {asking && <Before all={all} yes={ask} close={() => setAsking(false)} />}
        {next && <AddPassword first={next} close={() => setNext(null)} leave={() => {}} done={again} />}
        {s.localSignIn === 'skip' && (s.hiddenIsLocal || s.notLocal === 'hidden') && <HiddenVisits on={s.hiddenIsLocal} set={hide} />}</div></div></>}
    </div>
  </>
}

const without = (p: Somebody) => !p.canSignIn && !p.invited
/** What asking everyone to sign in means for each person, before it happens. */
function Before({ all, yes, close }: { all: Somebody[]; yes: () => void; close: () => void }) {
  const n = all.filter((p) => p.canSignIn).length, out = all.filter((p) => without(p) && !p.owner)
  return (
    <Box close={close}>
      <h3>Ask everyone to sign in?</h3>
      {n > 0 && <p>{n} {n > 1 ? 'people have' : 'person has'} a password already.</p>}
      <div class="rows">{out.map((p) => <div key={p.id} class="row"><Mug p={p} class="s40" /><div class="mid"><div class="strong">{p.name}</div><p class="hint">{p.trusted ? 'Adds an email and password' : 'Asks you to let them in'} at their next visit</p></div></div>)}</div>
      <p class="hint">If somebody can’t get in then, you can make them a sign-in link next to their name on this page.</p>
      <div class="acts"><button class="btn" onClick={yes}>Ask everyone</button><button class="btn sec" onClick={close}>Cancel</button></div>
    </Box>
  )
}
/** `tried` is when it should have been emailed. */
type Made = Invite & { tried?: boolean }
const LinkFor = ({ p, made }: { p: Somebody; made: (i: Made) => void }) => <Act class="btn sm sec" act={async () => { const email = p.invited && p.email, r = await run<Invite>('POST', `/people/${p.id}/invite`, email ? { email } : undefined); if (r) { made({ ...r, tried: !!email }); loadPeople().catch(() => {}) } return r }}>{!p.invited ? 'Make a sign-in link' : p.email ? 'Send again' : 'New link'}</Act>

/** Browsers that only picked a name, and want to add a password for it. */
function Asks() {
  const [all, setAll] = useState<Ask[]>([]), { asks } = session.value
  useEffect(() => { if (asks) get<Ask[]>('/people/asks').then(setAll, () => {}); else setAll([]) }, [asks])
  const answer = async (a: Ask, allow: boolean) => { const ok = await run('POST', '/people/asks/' + a.id, { allow }); if (ok) toast(allow ? `${a.person.name} can add a password now` : 'Refused', 'done'); return ok }
  return <>{all.map((a) => <Box key={a.id} asked={false}><div class="has"><Mug p={a.person} class="s40" /><div class="mid"><h3>Is this {a.person.name}?</h3><p class="hint">{a.browser} · {when(a.at)}</p></div></div><p>Somebody picked this name there, and wants to add an email and password. If you allow it, only they get in as {a.person.name}.</p><div class="acts"><Act class="btn" act={() => answer(a, true)}>Allow</Act><Act class="btn sec" act={() => answer(a, false)}>Refuse</Act></div></Box>)}</>
}

/** For a browser that only picked a name. It goes on by itself once the owner says yes. */
export function Vouch() {
  const { person, known } = session.value, me = (person ?? known)!, waits = me.asked === 'asking'
  const look = () => get<Session>('/session').then((s) => { session.value = s }, () => {})
  useEffect(() => { const t = waits && setInterval(look, 3000); return () => clearInterval(t || 0) }, [waits])
  return <>
    <p>{waits ? `Waiting for ${me.owner ? 'you to allow it there' : 'the owner to allow it'}, in Settings > People.`
      : me.asked ? 'The owner refused this.'
      : `This browser only picked your name, so ${me.owner ? 'allow this in the one where you set up Boardie. If that one is gone, run “boardie reset-password” on the server.' : 'the owner has to allow this first. That way nobody else can take your place.'}`}</p>
    {waits ? <Wait /> : <Act class="btn" act={async () => { const ok = await run('POST', '/me/ask'); await look(); return ok }}>{me.asked ? 'Ask again' : me.owner ? 'Ask there' : 'Ask the owner'}</Act>}
  </>
}

const Tag = ({ children }: { children: ComponentChildren }) => <span class="tag">{children}</span>

/** With `asks`, everyone has to sign in, so somebody without a password needs a link to get in again. */
function PersonLine({ p, asks, made }: { p: Somebody; asks: boolean; made: (i: Made) => void }) {
  const mine = session.value.person!, me = p.id === mine.id, manage = mine.owner || p.invitedByYou && p.invited
  const boards = p.onlyAdminOf ? ` ${plural(p.onlyAdminOf, 'board')} that only ${p.name} manages ${p.onlyAdminOf === 1 ? 'becomes' : 'become'} yours.` : ''
  const remove = () => { question.value = { title: `Remove ${p.name}?`, text: p.invited ? 'Their link stops working.' : `${p.name} and their agents lose access right away. Their comments and changes stay, under the same name.${boards}`, label: 'Remove', wait: true, yes: async () => { if (await run('DELETE', '/people/' + p.id)) { toast(`${p.name} is removed`, 'deleted'); loadPeople().catch(() => {}) } } } }
  const until = p.inviteUntil && new Date(p.inviteUntil)
  const about = !manage ? me && 'This is you' : p.invited ? <>{p.email && <>Sent to {p.email}<br /></>}{until && +until > Date.now() ? `The link works until ${until.toLocaleDateString(undefined, { day: 'numeric', month: 'long' })}` : 'The link doesn’t work any more'}</>
    : <>{p.email || !p.canSignIn && (asks ? p.trusted ? 'Adds a password at their next visit' : 'No password, so they can’t sign in' : 'No password, so only on your local network') || p.lockedOut && 'Can’t sign in: their provider isn’t set up any more'}{(p.email || !p.canSignIn || p.lockedOut) && <br />}{me ? 'This is you' : active(p)}</>
  return (
    <div class="row agent"><Mug p={p} class="s40" /><div class="mid"><div class="strong">{p.name}{p.owner && <Tag>Owner</Tag>}{p.invited && <Tag>Invited</Tag>}</div><p class="hint">{about}</p></div>
      {!me && manage && <div class="acts">{(p.invited || asks && !p.canSignIn || p.lockedOut) && <LinkFor p={p} made={made} />}<button class="btn sm sec" aria-label={`Remove ${p.name}`} onClick={remove}>Remove</button></div>}</div>
  )
}

/** Boardie emailed the invite, or there is a link to send. */
const Sent = ({ invite: { person, url, tried }, close }: { invite: Made; close: () => void }) => <Box><div><h3>{url ? `Send this link to ${person.name}` : `The invitation is on its way to ${person.name}`}</h3><p class="hint">{url ? <>{tried && 'The email couldn’t be sent, so send it yourself. '}{!person.invited && 'They open it, and choose an email and password. '}It works once, for 7 days, and can’t be shown again.{!tried && ' Boardie doesn’t send it for you.'}</> : <>It went to {person.email}, and works for 7 days. If it doesn’t arrive, have them look in their spam.</>}</p></div>{url && <Code text={url} first />}<div class="acts"><button class="btn" onClick={close}>Done</button></div></Box>
/** To invite somebody to one board. `children` asks what they can do there, and `add` puts them on it. */
export function Inviting({ close, leave, add, sent, children }: { close: () => void; leave: () => void; add: (person: string) => Promise<unknown>; sent: () => void; children: ComponentChildren }) {
  const [made, setMade] = useState<Made | null>(null)
  return made ? <Sent invite={made} close={close} /> : <InviteForm close={close} leave={leave} made={(i) => { setMade(i); sent() }} add={add}>{children}</InviteForm>
}

function InviteForm({ close, leave, made, add, children }: { close: () => void; leave: () => void; made: (i: Made) => void; add?: (person: string) => Promise<unknown>; children?: ComponentChildren }) {
  const [name, setName] = useState(''), [email, setEmail] = useState(''), { send, busy, alert } = useForm(), sends = !!email.trim()
  const invite = async () => { const r = await call<Invite>('POST', '/invites', { name, email: email.trim() }); await add?.(r.data.person.id); return r }
  return (
    <Box close={close} leave={leave}>
      <h3>Invite someone</h3>
      <form class="stack" onSubmit={async (e) => { e.preventDefault(); const r = await send(invite); if (r) { made({ ...r.data, tried: sends }); loadPeople().catch(() => {}) } }}>
        <div><label class="l" for="in">Name</label><input class="field" id="in" ref={focus} maxLength={80} autocomplete="off" value={name} onInput={(e) => setName(e.currentTarget.value)} /><p class="hint under">They can still change it.</p></div>
        {session.value.canEmail && <div><label class="l" for="im">Email (optional)</label><input class="field" id="im" type="email" autocomplete="off" value={email} onInput={(e) => setEmail(e.currentTarget.value)} /><p class="hint under">Boardie sends the invitation there. Without it, you get a link to send yourself.</p></div>}
        {children}
        {alert}
        <div class="acts"><button class="btn" type="submit" {...saving(busy)}>{sends ? 'Send invitation' : 'Make a link'}</button></div>
      </form>
    </Box>
  )
}

/* You */

export const hues = ['blue', 'rose', 'green', 'violet', 'teal', 'orange', 'amber', 'lime'] as const
export type Hue = typeof hues[number]
export const Hues = ({ value, pick }: { value: string; pick: (c: Hue) => void }) => (
  <div><p class="l">Color</p><div class="hues" role="group" aria-label="Color">{hues.map((c) => <button key={c} type="button" class="face who" data-f={c} aria-label={c} aria-pressed={c === value} onClick={() => pick(c)} />)}</div></div>
)

const Pen = icon(Pencil), Upload = icon(ImageUp), Globe = icon(CircleUserRound), Off = icon(Palette)
function You() {
  const { s, load } = useSignIn(), me = session.value.person!, { oidcName: name, picks } = session.value
  const [changing, setChanging] = useState(() => location.hash.startsWith('#code=')), opener = useRef<HTMLButtonElement>(null)
  const face = useRef<HTMLButtonElement>(null), file = useRef<HTMLInputElement>(null), [menu, setMenu] = useState<{ keys: boolean } | null>(null), [box, setBox] = useState<File | 'gravatar' | null>(null)
  const shut = () => setChanging(false), close = () => { shut(); opener.current?.focus() }
  useEffect(() => {
    loadAgents().catch(() => { problem.value = 'Your agents and scripts couldn’t be loaded. Try again.' })
    const result = new URLSearchParams(location.search).get('oidc')
    if (result) { if (result === 'connected') toast(`${name} is connected`, 'done'); else problem.value = `Connecting ${name} didn’t work. Try again.`; history.replaceState(history.state, '', location.pathname) }
  }, [])
  if (!s) return <Wait />
  const change = async (v: Partial<Pick<Me, 'name' | 'recap'> & { color: Hue }>, id = 'me') => {
    const was = { name: me.name, color: me.color, recap: me.recap }
    if (!canEdit()) return
    setMe(v)
    const ok = await run('PATCH', '/me', v, id)
    if (!ok) setMe(was)
    return ok
  }
  const plain = async () => { const p = await run<PersonRef>('DELETE', '/me/picture', undefined, 'me'); if (p) setMe({ ...p, picture: '' }); return p }
  const link = async () => { const r = await run<{ url: string }>('POST', '/oidc/start', { link: true }); if (r) location.assign(r.url); return r }
  const unlink = () => {
    if (!s.email && s.localSignIn !== 'skip') { problem.value = `You couldn’t get in without ${name}. Add an email and password first.`; return }
    question.value = { title: `Disconnect ${name}?`, text: s.email ? `You won’t be able to sign in with ${name} until you connect it again. You are signed out in every other browser.` : `You have no password, so you will only get in on your local network. ${s.local ? 'You are signed out in browsers on a public network.' : 'This browser isn’t on it, so you are signed out here too.'}`, label: 'Disconnect', wait: true, yes: async () => { if (await run('DELETE', '/oidc')) { if (!s.email) return location.reload(); await load(); toast(`${name} is disconnected`, 'done') } } }
  }
  const unbox = () => { setBox(null); face.current?.focus() }
  const fold = () => { setMenu(null); face.current?.focus() }, r = menu && face.current!.getBoundingClientRect()
  const item = (Icon: typeof Pen, text: string, act: () => void, off = false) => <button class="item" role="menuitem" disabled={off} onClick={() => { fold(); act() }}><Icon />{text}</button>
  return <>
    <div class="that"><button class="mug" ref={face} data-tip="Change your picture" aria-label="Change your picture" aria-haspopup="menu" aria-expanded={!!menu} onClick={(e) => setMenu({ keys: !e.detail })}><Mug p={me} class="s64" /><span><Pen /></span></button><input type="file" accept="image/*" hidden ref={file} onChange={(e) => { setBox(e.currentTarget.files?.[0] ?? null); e.currentTarget.value = '' }} /><div><label class="l" for="me">Name<State id="me" /></label><Edit id="me" held="me" maxLength={80} autocomplete="off" value={me.name} save={(v) => change({ name: v })} /><p class="hint under">Others see it next to what you change.</p></div></div>
    {!me.picture && <Hues value={me.color} pick={(color) => change({ color })} />}
    {box && (box === 'gravatar' ? <Gravatar email={s.email} close={unbox} /> : <Crop key={box} file={box} close={unbox} />)}
    {r && <div class="veil" onClick={(e) => { if (e.target === e.currentTarget) fold() }}>
      <Menu x={r.left} y={r.bottom + 6} above={r.top - 6} width={210} label="Your picture" take={menu.keys || 'menu'} close={fold}>
        {item(Upload, 'Upload a picture', () => file.current!.click())}
        {item(Globe, 'Use your Gravatar', () => setBox('gravatar'))}
        {item(Off, 'Use a color instead', plain, !me.picture)}
      </Menu>
    </div>}
    <div class="rows">
      <div class="row split"><div class="mid"><h3>Email and password</h3><p class="hint">{s.email || (s.oidcLinked || !picks ? 'Not set up' : `Not set up, so anyone on this network can pick “${me.name}”. With a password only you can, and you can sign in from any other network.`)}</p></div><Opener open={changing} class="sm sec" icon={s.email ? Pen : undefined} button={opener} onClick={() => setChanging(!changing)}>{s.email ? 'Change password' : 'Add'}</Opener></div>
      {changing && (s.email ? <ChangePassword close={close} leave={shut} /> : <AddPassword close={close} leave={shut} done={load} />)}
      {name && <div class="row"><div class="mid"><h3>{name}</h3><p class="hint">{s.oidcLinked ? 'Connected' : 'Not connected yet'}</p></div>
        {s.oidcLinked ? <button class="btn sm sec" onClick={unlink}>Disconnect</button> : <Act class="btn sm sec" act={link}>Connect</Act>}</div>}
      <Toggle id="recap" label="Tell me what changed while I was away" hint="A message on each board, on all of your devices. Without it, “Recent changes” in the menu of a board still shows everything." on={me.recap} set={(recap) => change({ recap }, 'recap')} />
      <div class="row"><div class="mid"><h3>This device</h3><p class="hint">{picks ? `It remembers that you are ${me.name}.` : 'You’re signed in.'}</p></div><Act class="btn sm sec" quiet act={leave}>{picks ? <><Switch />Switch person</> : <><Out />Sign out</>}</Act></div>
      <Farewell />
    </div>
  </>
}

/** Somebody moves and zooms their picture under a circle. What it shows is what is sent. */
function Crop({ file, close }: { file: File; close: () => void }) {
  const [img, setImg] = useState<ImageBitmap | null>(null), [{ x, y, zoom }, set] = useState({ x: 0, y: 0, zoom: 1 })
  const ref = useRef<HTMLCanvasElement>(null), fingers = useRef(new Map<number, PointerEvent>())
  useEffect(() => { createImageBitmap(file, { resizeWidth: 1600, resizeQuality: 'high' }).then(setImg, () => { close(); problem.value = 'That picture can’t be opened. Choose a PNG, JPEG, GIF, or WebP file.' }) }, [])
  // `x` and `y` are how far its middle is from the middle of the circle. Both count in widths of the circle.
  const short = img ? Math.min(img.width, img.height) : 1, wide = img ? img.width / short : 1, high = img ? img.height / short : 1
  const move = (dx: number, dy: number, by = 1) => set((s) => {
    const zoom = Math.min(5, Math.max(1, s.zoom * by)), keep = (v: number, size: number) => { const most = (size * zoom - 1) / 2; return Math.min(most, Math.max(-most, v)) }
    return { x: keep((s.x * zoom) / s.zoom + dx, wide), y: keep((s.y * zoom) / s.zoom + dy, high), zoom }
  })
  useLayoutEffect(() => {
    const c = ref.current!.getContext('2d')!, n = c.canvas.width, w = wide * zoom * n, h = high * zoom * n
    c.fillStyle = '#fff'
    if (img) { c.fillRect(0, 0, n, n); c.drawImage(img, (n - w) / 2 + x * n, (n - h) / 2 + y * n, w, h) }
  })
  /** Where the fingers are together, and how far apart. */
  const hand = () => { const [a, b = a] = [...fingers.current.values()]; return { x: (a!.clientX + b!.clientX) / 2, y: (a!.clientY + b!.clientY) / 2, apart: Math.hypot(a!.clientX - b!.clientX, a!.clientY - b!.clientY) } }
  const drag = (e: PointerEvent) => {
    if (!fingers.current.has(e.pointerId)) return
    const was = hand(), n = ref.current!.clientWidth
    fingers.current.set(e.pointerId, e)
    const now = hand()
    move((now.x - was.x) / n, (now.y - was.y) / n, was.apart ? now.apart / was.apart : 1)
  }
  const lift = (e: PointerEvent) => { fingers.current.delete(e.pointerId) }
  const key = (e: KeyboardEvent) => { const d = { ArrowLeft: [-.02, 0], ArrowRight: [.02, 0], ArrowUp: [0, -.02], ArrowDown: [0, .02] }[e.key]; if (d) { e.preventDefault(); move(d[0]!, d[1]!) } }
  const save = async () => {
    const form = new FormData()
    form.set('file', await new Promise<Blob>((done) => { ref.current!.toBlob((b) => done(b!)) }), 'me.png')
    const p = await run<PersonRef>('PUT', '/me/picture', form, 'me')
    if (p) { setMe(p); close() }
    return p
  }
  return (
    <Box close={close}>
      <div class="crop" onPointerDown={(e) => { e.currentTarget.setPointerCapture(e.pointerId); fingers.current.set(e.pointerId, e) }} onPointerMove={drag} onPointerUp={lift} onPointerCancel={lift} onWheel={(e) => { e.preventDefault(); move(0, 0, Math.exp(-e.deltaY / 400)) }}>
        <canvas width="416" height="416" tabIndex={0} role="application" aria-label="Your picture. Move it with the arrow keys." ref={(el) => { ref.current = el; focus(el) }} onKeyDown={key} />
      </div>
      <label class="l">Zoom<input type="range" min="1" max="5" step="any" value={zoom} onInput={(e) => move(0, 0, +e.currentTarget.value / zoom)} /></label>
      <p class="hint">Drag the picture to move it.</p>
      <div class="acts"><Act class="btn" quiet disabled={!img} act={save}>Use this picture</Act><button class="btn sec" onClick={close}>Cancel</button></div>
    </Box>
  )
}

function Gravatar({ email: own, close }: { email: string | undefined; close: () => void }) {
  const [email, setEmail] = useState(own ?? ''), { send, busy, alert } = useForm()
  return (
    <Box close={close}>
      <form class="stack" onSubmit={async (e) => { e.preventDefault(); const p = await send(() => call<PersonRef>('POST', '/me/picture/gravatar', { email })); if (p) { setMe(p.data); close() } }}>
        <div><label class="l" for="ge">Email address at Gravatar</label><input class="field" id="ge" type="email" required autocomplete="email" ref={focus} value={email} onInput={(e) => setEmail(e.currentTarget.value)} /><p class="hint under">Boardie sends Gravatar a scrambled form of it, and keeps the picture but not the address. If your Gravatar changes, do this again.</p>{alert}</div>
        <div class="acts"><button class="btn" type="submit" {...saving(busy)}>Use this Gravatar</button><button class="btn sec" type="button" onClick={close}>Cancel</button></div>
      </form>
    </Box>
  )
}

/** `first` is for what can only change once this is there. */
function AddPassword({ first, close, leave, done }: { /** What only works with a way to sign in, so it is saved together with that. */ first?: Partial<SignInSettings>; close: () => void; leave: () => void; done: () => void }) {
  const [email, setEmail] = useState(''), [password, setPassword] = useState(''), [sent, setSent] = useState(false), [code, setCode] = useState('')
  const { send, busy, setError, alert } = useForm()
  const add = (emailCode?: string) => send(async () => {
    try {
      if ((await call<Confirming>('PUT', '/password', { email, password, emailCode, ...first })).data.emailed) { setCode(''); setSent(true); return true }
    } catch (e) {
      if (emailCode && wrongCode(e)) { setCode(emailCode); setSent(true) }
      throw e
    }
    history.replaceState(history.state, '', location.pathname)
    setMe({ hasPassword: true }); done(); close(); toast('Email and password added', 'done')
    return true
  }), back = () => { setSent(false); setError('') }
  const link = useLink(sent, email, add, () => location.replace('/settings'))
  useEffect(() => { if (link.email) setEmail(link.email) }, [])
  const save = () => sent && !code.trim() ? setError(typeCode) : add(sent ? code : link.codeFor(email))
  if (!session.value.person!.trusted) return <Box close={close}><Vouch /></Box>
  if (link.waiting) return <Wait />
  return (
    <Box close={close} leave={leave}>
      <p>{sent ? codeSent(email) : link.code ? chooseAgain : first ? 'First add an email and password for yourself, so that you can still get in. Your choice is saved with them.' : session.value.teams ? 'With these you can sign in too.' : 'With these you can sign in from any network. From then on, each new device asks for them, also on your local network.'}</p>
      <form class="stack" onSubmit={(e) => { e.preventDefault(); save() }}>
        {sent ? <EmailCode value={code} set={setCode} again={() => add()} /> : <><Email value={email} set={setEmail} first /><Password value={password} set={setPassword} fresh /></>}
        {alert}
        <div class="acts"><button class="btn" type="submit" {...saving(busy)}>Add</button>{sent && <button class="btn sec" type="button" onClick={back}>Back</button>}{first && <button class="btn sec" type="button" onClick={close}>Cancel</button>}</div>
      </form>
    </Box>
  )
}

/** Something to tick, with a line of text under it. */
export const Tick = ({ on, some, set, label, hint, face }: { on: boolean; /** Not all of what it stands for is ticked. */ some?: boolean; set: (on: boolean) => void; label: string; hint?: string; face?: ComponentChildren }) => (
  // Without a value while it is off, an untouched form still counts as empty.
  <label class="pickone"><input class="check" type="checkbox" checked={on} indeterminate={some} value={on ? 'on' : ''} onChange={(e) => set(e.currentTarget.checked)} />{face}<span><span class="strong">{label}</span>{hint && <span class="hint">{hint}</span>}</span></label>
)

function ChangePassword({ close, leave }: { close: () => void; leave: () => void }) {
  const [current, setCurrent] = useState(''), [password, setPassword] = useState(''), [ids, setIds] = useState<string[]>([])
  const agents = (shownAgents.value ?? []).filter((a) => !a.paused), pause = agents.filter((a) => ids.includes(a.id))
  const save = async (e: Event) => {
    e.preventDefault()
    if (!await send(() => call('POST', '/password', { current, password, pauseAgents: pause.map((a) => a.id) }))) return
    close()
    const n = pause.length
    if (agents.length) toast(`Password changed. ${!n ? 'Your agents and scripts still have access' : `${n > 3 ? `${n} agents and scripts` : list(pause.map((a) => a.name))} ${n > 1 ? 'are' : 'is'} paused`}.`, 'done', () => go('/settings/agents'), undefined, 'Check them')
    else toast('Password changed. You are signed out in every other browser.', 'done')
  }
  const { send, busy, alert } = useForm()
  return (
    <Box close={close} leave={leave}>
      <form class="stack" onSubmit={save}>
        <input type="text" autocomplete="username" hidden />
        <Password id="pc" label="Current password" value={current} set={setCurrent} first />
        <Password label="New password" value={password} set={setPassword} fresh hint=" You are signed out in every other browser." />
        {agents.length > 0 && <div role="group" aria-labelledby="pp"><p class="l" id="pp">Pause agents and scripts</p><p class="hint">They keep their access, unless you pause them here. Do that if someone else may have gotten in. You can resume them at any time.</p>
          {agents.length > 1 && <Tick on={pause.length === agents.length} some={pause.length > 0 && pause.length < agents.length} set={(on) => setIds(on ? agents.map((a) => a.id) : [])} label={`All ${agents.length}`} />}
          <div class="picks">{agents.map((a) => <Tick key={a.id} on={ids.includes(a.id)} set={(on) => setIds(on ? [...ids, a.id] : ids.filter((id) => id !== a.id))} face={<Face name={a.name} color={a.color} icon={a.icon} />} label={a.name} hint={active(a)} />)}</div></div>}
        {alert}
        <div class="acts"><button class="btn" type="submit" {...saving(busy)}>Save</button></div>
      </form>
    </Box>
  )
}

/* Appearance */

const themes: { id: Theme; label: string }[] = [{ id: 'system', label: 'Match my device' }, { id: 'light', label: 'Light' }, { id: 'dark', label: 'Dark' }]
const Appearance = () => (
  <div class="rows">
    <Seg class="themes" label="Theme" options={themes} value={theme.value} pick={setTheme} />
    <Toggle id="seasonal" label="Seasonal surprises" hint="Small extras for the time of year, such as snow in winter." on={seasonal.value} set={setSeasonal} />
    <Toggle id="letters" label="Single-letter shortcuts" hint="Keys such as N for a new card. Turn them off if you control the browser by voice." on={letters.value} set={setLetters} />
    {(offer.value || apple) && <div class="row"><div class="mid"><h3>{title}</h3><p class="hint"><About /></p></div>{offer.value && <button class="btn sm sec" onClick={install}>Set it up</button>}</div>}
  </div>
)

/* Updates */

const repo = 'https://github.com/ubermuda/boardie'

function News() {
  const [u, set] = useState<Updates | null>(null)
  const { version, released } = session.value
  useEffect(() => { get<Updates>('/updates').then(set, () => { problem.value = 'This couldn’t be loaded. Try again.' }) }, [])
  if (!u) return <Wait />
  const check = async () => { const r = await run<Updates>('POST', '/updates/check'); if (r) set(r); return r }
  const daily = async () => { const was = u; set({ ...u, daily: !u.daily }); const r = await run<Updates>('PATCH', '/updates', { daily: !was.daily }, 'daily'); set((now) => r ? { ...now!, daily: r.daily } : was) }
  const { latest, checkedAt } = u
  const found = !checkedAt ? 'Click to see if there is a new version.' : !latest ? 'There is no release yet.' : u.newer ? `Version ${latest.version} is out.` : released ? 'You have the latest version.' : `The latest release is ${latest.version}.`
  return (
    <div class="rows">
      <div class="row split"><div class="mid"><h3>{version === 'dev' ? 'Built from source' : `Boardie ${spoken(version)}`}</h3><p class="hint" role="status">{found}{checkedAt && ` Checked ${when(checkedAt).replace(/^./, (c) => c.toLowerCase())}.`}</p></div><Act class="btn sm sec" act={check}>Check for updates</Act></div>
      {latest && (u.newer || version === 'dev') && <Box asked={false}>
        <div><h3>What’s new in {latest.version}</h3><p class="hint">{when(latest.publishedAt)}. <a href={latest.url} target="_blank" rel="noreferrer">See it on GitHub</a></p></div>
        {latest.notes && <div class="read"><Markdown text={latest.notes} /></div>}
        <div><h3>How to update</h3><p>Run this in the folder where you installed Boardie. It makes a backup first.</p><Code text={'scripts/backup && docker compose pull && docker compose up -d'} />
          <p class="hint under">Not using Docker Compose? <a href={repo + '/blob/main/docs/install.md#update'} target="_blank" rel="noreferrer">The install guide</a> has the other ways.</p></div>
      </Box>}
      <Toggle id="daily" label="Check every day" hint="Asks GitHub once a day, and shows a message when there is a new version. Nothing about your install is sent." on={u.daily} set={daily} />
    </div>
  )
}
