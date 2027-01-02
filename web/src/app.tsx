import { Archive as ArchiveShape, Check, Clock, Link, RefreshCw, Search as Glass, Snowflake, Trash, TriangleAlert, Undo2, UserRound } from 'lucide'
import { signal } from '@preact/signals'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { Page } from './bar'
import { BoardFilter, BoardMenu, BoardPeople, BoardScreen } from './board'
import { BoardsScreen } from './boards'
import { About, answered, apple, install, offer, suggest, title } from './install'
import { command, isShortcut, layers } from './keyboard'
import { InHand } from './order'
import { Me } from './me'
import { dismiss, fresh, lines, opened, recent, show, watch } from './recap'
import { fromCli, path, rename } from './router'
import { cardPath, changes, hasNotes, here, installed, isCard, isID, loadBoard, loadCard, online, openPath, openView, run, session, settled, shownBoard, until } from './store'
import { season, seasonal, snowing, toggleSnow } from './seasons'
import { Switcher, Waiting } from './switcher'
import { edge } from './theme'
import { type Kind, shownToast } from './toast'
import type { Release } from './types'
import { Act, Ask, Close, Down, icon, focus, later, list, Logo, plural, question, Said, State, Wait } from './ui'

const CardDialog = later(() => import('./rest').then((m) => m.CardDialog))
const Archive = later(() => import('./rest').then((m) => m.ArchiveScreen))
const FilterLine = later(() => import('./rest').then((m) => m.FilterLine))
const ForYou = later(() => import('./rest').then((m) => m.ForYou))
const Settings = later(() => import('./pages').then((m) => m.SettingsScreen), () => <main class="lists"><Wait /></main>)
const RecapList = later(() => import('./rest').then((m) => m.RecapList))
const Search = later(() => import('./rest').then((m) => m.Search))
const Shortcuts = later(() => import('./rest').then((m) => m.Shortcuts))
const WhatsNew = later(() => import('./rest').then((m) => m.WhatsNew))
const Gate = later(() => import('./pages').then((m) => m.Gate))

/** Gets the rest of the app while nothing else is going on. The settings only come once the pointer is on the way to them. */
export function preload() {
  const go = () => { for (const part of [CardDialog, Search, Archive, ForYou, RecapList]) part.preload() }
  'requestIdleCallback' in window ? requestIdleCallback(go) : setTimeout(go, 300)
}

export function App() {
  const [, kind, id] = path.value.split('/')
  const s = session.value
  const closed = s.state !== 'open' || s.askLocal || !s.person?.named || s.terms?.changed || kind === 'sign-in' && !!fromCli || /^(reset|approve|join|waiting)$/.test(kind ?? '')
  // An address has the short code. From here on it is the ID.
  const { ref, card, board } = here.value
  const at = closed ? undefined : card && board ? cardPath(card) : board ? openPath(board) : undefined
  // The code of something new comes a moment later, and an old one is replaced.
  // So has a board its filter.
  const by = card ? undefined : changes.value
  useLayoutEffect(() => { if (at) rename(at, by) }, [at, ref, by])
  const shown = board ? shownBoard(board).value?.board : undefined, view = openView.value && openView.value.name + ' · '
  useLayoutEffect(() => {
    document.documentElement.dataset.c = shown?.color ?? 'blue'
    document.title = shown && !closed ? `${view ?? ''}${shown.name} · Boardie` : 'Boardie'
    edge(!closed)
  }, [shown?.color, shown?.name, view, closed])
  // Search waits under a card that was opened from it, and doesn't come along to another page.
  useLayoutEffect(() => { if (path.value !== finding.peek() && !(ref && isCard(ref))) finding.value = null }, [path.value])
  useEffect(() => watch(closed ? undefined : board), [closed, board])
  if (closed) return <><Gate at={kind ?? ''} /><Toast /></>
  return (
    <div class="kb">
      {!online.value && <div role="status" class="lost">Connection lost. Editing is paused, and your unsaved text is still here.</div>}
      <Bar board={board} at={kind ?? ''} />
      {board && <FilterLine key={board} id={board} />}
      {ref && !board ? <Find key={ref} id={card ?? ref} card={isCard(ref)} /> : board ? <BoardScreen key={board} id={board} card={!!card} /> : kind === 'for-you' ? <ForYou /> : kind === 'archive' ? <Archive /> : kind === 'settings' ? <Settings tab={id ?? ''} /> : <BoardsScreen />}
      {card && board && <CardDialog key={card} id={card} board={board} />}
      {finding.value !== null && <Search from={finding.value} board={board} close={() => { finding.value = null }} />}
      <InHand />
      <Ask />
      <div class="newsat"><Recap board={board} /><News /></div>
      {read.value && <WhatsNew release={read.value} close={() => { read.value = null }} />}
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
export const Look = icon(Glass, 20)

/** The page that search was opened on, while it is open. */
const finding = signal<string | null>(null)
export const find = () => { finding.value ??= path.value }

function Bar({ board, at }: { board: string | undefined; at: string }) {
  const [keys, setKeys] = useState(false)
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      const search = isShortcut(e, '/', 1) || e.key.toLowerCase() === 'k' && e[command.key] && !e.altKey && !e.shiftKey && layers() < 2
      if (!search && !isShortcut(e, '?', 1)) return
      e.preventDefault(); search ? find() : setKeys(true)
    }
    addEventListener('keydown', key)
    return () => removeEventListener('keydown', key)
  }, [])
  const on = (k: string) => at === k ? 'page' as const : undefined
  return (
    <header class="top">
      <Switcher board={board} at={at} />
      {board && <><BoardMenu key={board} id={board} /><BoardFilter key={'f' + board} id={board} /></>}
      <div class="ends">
        {board && <BoardPeople key={board} id={board} />}
        <div class="gap" />
        {seasonal.value && !season() && <button class="flake" aria-label="Let it snow" aria-pressed={snowing.value} data-tip="Let it snow" onClick={toggleSnow}><Flake /></button>}
        <button class="look" aria-label="Search" data-tip="Search" aria-haspopup="dialog" onClick={find}><Look /></button>
        <a class="wide" href="/for-you" aria-current={on('for-you')}>For you<Waiting /></a>
        <a class="wide" href="/" aria-current={on('')}>Boards</a>
        <button class="wide" onClick={() => setKeys(true)}>Shortcuts</button>
        <Me here={on('settings')} soon={Settings.preload} />
      </div>
      {keys && <Shortcuts close={() => setKeys(false)} />}
    </header>
  )
}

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

/** The notes of the version that is installed, while somebody reads them. */
const read = signal<Release | null>(null)
const readNotes = async () => { read.value = await run<Release>('GET', '/updates/installed') ?? null }

/** Says that the server runs another version than this page, or once that there is a new one. Reading about that counts as seen. When there is nothing to say, it can suggest a window of its own. */
function News() {
  const { update, asks, teams } = session.value, there = path.value === '/settings/updates'
  const seen = () => { run('POST', '/updates/dismiss', { version: update!.version }); session.value = { ...session.value, update: undefined } }
  useEffect(() => { if (update && there) seen() }, [update, there])
  const other = installed.value
  if (other) return <div role="status"><div class="news"><Version /><p><b>{teams ? 'There is a new version of Boardie' : `${other.version ? `Boardie ${other.version}` : 'Another version'} is installed`}</b><span class="both">{hasNotes(other.version) && <Act class="link" act={readNotes}>See what’s new</Act>}<Act class="link" act={reload}>Reload this page</Act></span></p><button class="ico" onClick={() => { installed.value = null }}><Close size={14} label="Dismiss" /></button></div></div>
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
