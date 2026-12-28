import { Archive as ArchiveShape, Check, Clock, Link, RefreshCw, Snowflake, Trash, TriangleAlert, Undo2, UserRound } from 'lucide'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { Page } from './bar'
import { BoardMenu, BoardPeople, BoardScreen } from './board'
import { BoardsScreen } from './boards'
import { About, answered, apple, install, offer, suggest, title } from './install'
import { alt, isTyping, letters } from './keyboard'
import { Me } from './me'
import { dismiss, fresh, lines, opened, recent, show, watch } from './recap'
import { fromCli, path, rename } from './router'
import { boardPath, cardPath, here, installed, isCard, isID, loadBoard, loadCard, notesOf, online, run, session, settled, shownBoard, until } from './store'
import { season, seasonal, snowing, toggleSnow } from './seasons'
import { Switcher, Waiting } from './switcher'
import { edge } from './theme'
import { type Kind, shownToast } from './toast'
import { Act, Ask, Close, Dialog, Down, icon, focus, later, list, Logo, plural, question, Said, State, Wait } from './ui'

const CardDialog = later(() => import('./rest').then((m) => m.CardDialog))
const Archive = later(() => import('./rest').then((m) => m.ArchiveScreen))
const ForYou = later(() => import('./rest').then((m) => m.ForYou))
const Settings = later(() => import('./pages').then((m) => m.SettingsScreen))
const RecapList = later(() => import('./rest').then((m) => m.RecapList))
const Gate = later(() => import('./pages').then((m) => m.Gate))

/** Gets the rest of the app while nothing else is going on. */
export function preload() {
  const go = () => { for (const part of [CardDialog, Archive, ForYou, Settings, RecapList]) part.preload() }
  'requestIdleCallback' in window ? requestIdleCallback(go) : setTimeout(go, 300)
}

export function App() {
  const [, kind, id] = path.value.split('/')
  const s = session.value
  const closed = s.state !== 'open' || s.askLocal || !s.person?.named || s.terms?.changed || kind === 'sign-in' && !!fromCli || /^(reset|approve|join|waiting)$/.test(kind ?? '')
  // An address has the short code. From here on it is the ID.
  const { ref, card, board } = here.value
  const at = closed ? undefined : card && board ? cardPath(card) : board ? boardPath(board) : undefined
  // The code of something new comes a moment later, and an old one is replaced.
  useLayoutEffect(() => { if (at && at !== path.peek()) rename(at) }, [at, ref])
  const shown = board ? shownBoard(board).value?.board : undefined
  useLayoutEffect(() => {
    document.documentElement.dataset.c = shown?.color ?? 'blue'
    document.title = shown && !closed ? `${shown.name} · Boardie` : 'Boardie'
    edge(!closed)
  }, [shown?.color, shown?.name, closed])
  useEffect(() => watch(closed ? undefined : board), [closed, board])
  if (closed) return <><Gate at={kind ?? ''} /><Toast /></>
  return (
    <div class="kb">
      {!online.value && <div role="status" class="lost">Connection lost. Editing is paused, and your unsaved text is still here.</div>}
      <Bar board={board} at={kind ?? ''} />
      {ref && !board ? <Find key={ref} id={card ?? ref} card={isCard(ref)} /> : board ? <BoardScreen key={board} id={board} card={!!card} /> : kind === 'for-you' ? <ForYou /> : kind === 'archive' ? <Archive /> : kind === 'settings' ? <Settings tab={id ?? ''} /> : <BoardsScreen />}
      {card && board && <CardDialog key={card} id={card} board={board} />}
      <Ask />
      <div class="newsat"><Recap board={board} /><News /></div>
      <Toast />
      <Said />
    </div>
  )
}

function Find({ id, card }: { id: string; card: boolean }) {
  const [missing, setMissing] = useState(isID(id) && !card)
  useEffect(() => { if (!missing) until(() => (card ? loadCard : loadBoard)(id)).then((ok) => setMissing(!ok)) }, [id])
  return missing ? <Page><div class="wrap"><h1>This {card ? 'card' : 'board'} doesn’t exist</h1><p class="hint big">It may have been deleted, or it isn’t shared with you any more. <a href="/">See your boards</a></p></div></Page> : <main class="lists"><Wait /></main>
}

const Flake = icon(Snowflake, 20)

function Bar({ board, at }: { board: string | undefined; at: string }) {
  const [keys, setKeys] = useState(false)
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if (!letters.value || e.key !== '?' || isTyping(e)) return
      e.preventDefault(); setKeys(true)
    }
    addEventListener('keydown', key)
    return () => removeEventListener('keydown', key)
  }, [])
  const on = (k: string) => at === k ? 'page' as const : undefined
  return (
    <header class="top">
      <Switcher board={board} at={at} />
      {board && <BoardMenu key={board} id={board} />}
      <div class="ends">
        {board && <BoardPeople key={board} id={board} />}
        <div class="gap" />
        {seasonal.value && !season() && <button class="flake" aria-label="Let it snow" aria-pressed={snowing.value} data-tip="Let it snow" onClick={toggleSnow}><Flake /></button>}
        <a class="wide" href="/for-you" aria-current={on('for-you')}>For you<Waiting /></a>
        <a class="wide" href="/" aria-current={on('')}>Boards</a>
        <button class="wide" onClick={() => setKeys(true)}>Shortcuts</button>
        <Me here={on('settings')} soon={Settings.preload} />
      </div>
      {keys && <Shortcuts close={() => setKeys(false)} />}
    </header>
  )
}

const shortcuts = [['Move between cards', 'Arrow keys'], ['Move the card', 'Shift + arrow keys'], ['Open the card', 'Enter'], ['New card', 'N'], ['Archive the card', 'A'], ['Menu of the card', 'M'], ['Write a comment in an open card', 'C'], ['Use a button at the side of an open card', alt + ' + number'], ['Switch boards', 'B'], ['Close', 'Esc'], ['Show this list', '?']]
const Shortcuts = ({ close }: { close: () => void }) => (
  <Dialog label="Keyboard shortcuts" width={460} close={close}>
    <div class="head slim"><h2>Keyboard shortcuts</h2><button class="btn sm sec" onClick={close}>Close</button></div>
    {!letters.value && <p class="hint gapped">Single-letter shortcuts are off. <a href="/settings/appearance" onClick={close}>Change this</a></p>}
    <div>{shortcuts.filter(([, key]) => letters.value || key!.length > 1).map(([does, key]) => <div class="row tight" key={key}><span class="grow">{does}</span><kbd>{key}</kbd></div>)}</div>
  </Dialog>
)

const Past = icon(Clock), Version = icon(RefreshCw), Person = icon(UserRound)
/** What happened on the board while nobody was looking. */
function Recap({ board }: { board: string | undefined }) {
  const n = lines.value.length, open = opened.value
  const says = <b role="status">{recent.value ? 'Recent changes' : plural(n, 'change') + ' while you were away'}</b>
  return <div>{(n > 0 && session.value.person?.recap || open) && (
    <section class={'news recap ' + (!open && fresh.value?.touch || '')} aria-label={recent.value ? 'Recent changes' : 'While you were away'}>
      {open ? <div class="sum"><Past />{says}</div> : <button class="sum" aria-expanded={false} onClick={show}><Past />{says}<Down /></button>}
      {/* The arrow is gone once it is open, so the focus goes to what closes it. */}
      <button key={open} class="ico" ref={open ? focus : null} data-tip={open ? 'Close' : 'Dismiss'} aria-label={open ? 'Close' : 'Dismiss'} onClick={dismiss}><Close size={14} /></button>
      {open && board && <RecapList board={board} />}
    </section>
  )}</div>
}

/** Loads the page again, but never throws away text without asking. */
async function reload() {
  await settled()
  const typed = [...document.querySelectorAll<HTMLInputElement>(':is(input, textarea):not([data-kept])')].some((i) => /^(text|email|password)/.test(i.type) && !i.readOnly && i.value.trim() && i.value !== i.defaultValue)
  if (typed) question.value = { title: 'Reload this page?', text: 'You have text here that isn’t saved. It will be lost.', label: 'Reload', yes: () => location.reload() }
  else location.reload()
}

/** Says that the server runs another version than this page, or once that there is a new one. Reading about that counts as seen. When there is nothing to say, it can suggest a window of its own. */
function News() {
  const { update, asks, teams } = session.value, there = path.value === '/settings/updates'
  const seen = () => { run('POST', '/updates/dismiss', { version: update!.version }); session.value = { ...session.value, update: undefined } }
  useEffect(() => { if (update && there) seen() }, [update, there])
  const other = installed.value, notes = notesOf(other?.version)
  if (other) return <div role="status"><div class="news"><Version /><p><b>{teams ? 'There is a new version of Boardie' : `${other.version ? `Boardie ${other.version}` : 'Another version'} is installed`}</b><span class="both">{notes && <a href={notes} target="_blank" rel="noreferrer">See what’s new</a>}<Act class="link" act={reload}>Reload this page</Act></span></p><button class="ico" onClick={() => { installed.value = null }}><Close size={14} label="Dismiss" /></button></div></div>
  if (asks && path.value !== '/settings/people') return <div role="status"><div class="news"><Person /><p><b>{list(asks)} {asks.length > 1 ? 'ask' : 'asks'} for your OK</b><a href="/settings/people">Have a look</a></p></div></div>
  return <div role="status">{update && !there && <div class="news"><Version /><p><b>Boardie {update.version} is out</b><a href="/settings/updates">See what’s new</a></p><button class="ico" onClick={seen}><Close size={14} label="Dismiss" /></button></div>}
    {!update && suggest.value && (offer.value || apple) && path.value !== '/settings/appearance' && <div class="news"><Logo size={18} /><p><b>{title}</b><About />{offer.value && <button onClick={install}>Set it up</button>}</p><button class="ico" onClick={answered}><Close size={14} label="Dismiss" /></button></div>}</div>
}

const kinds: Record<Kind, ReturnType<typeof icon>> = { archived: icon(ArchiveShape), back: icon(Undo2), deleted: icon(Trash), link: icon(Link), done: icon(Check), problem: icon(TriangleAlert) }
function Toast() {
  const t = shownToast.value, Icon = t && kinds[t.kind]
  const el = useRef<HTMLDivElement>(null)
  // As a popover it is also above an open card.
  useLayoutEffect(() => { el.current?.hidePopover?.(); el.current?.showPopover?.() }, [t])
  return <div role="status" aria-live="polite">{Icon && <div class="toast" data-k={t.kind} popover="manual" ref={el}>{t.at && <State id={t.at} />}<Icon /><span>{t.text}</span>{t.undo && <button onClick={() => { shownToast.value = null; t.undo!() }}>{t.label}</button>}</div>}</div>
}
