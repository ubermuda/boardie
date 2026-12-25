import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import { BoardMenu, BoardScreen } from './board'
import { BoardsScreen } from './boards'
import { dismiss, lines, watch } from './recap'
import { path, rename } from './router'
import { boardID, boardOf, boardPath, cardID, cardPath, loadBoard, loadCard, online, run, session, shownBoard } from './store'
import { shownToast } from './toast'
import { Ask, Close, Dialog, Down, later, Logo, plural, State, Wait } from './ui'

const CardDialog = later(() => import('./card').then((m) => m.CardDialog))
const Archive = later(() => import('./archive').then((m) => m.ArchiveScreen))
const Settings = later(() => import('./settings').then((m) => m.SettingsScreen))
const RecapList = later(() => import('./recaplist').then((m) => m.RecapList))
const Gate = later(() => import('./gate').then((m) => m.Gate))

/** Gets the rest of the app while nothing else is going on. */
export function preload() {
  const go = () => { for (const part of [CardDialog, Archive, Settings, RecapList]) part.preload() }
  'requestIdleCallback' in window ? requestIdleCallback(go) : setTimeout(go, 300)
}

export function App() {
  const [, kind, id] = path.value.split('/')
  const s = session.value
  const closed = s.state !== 'open' || s.askLocal || kind === 'sign-in' && !s.signedIn || kind === 'reset' || kind === 'approve'
  // An address has the short code, or the ID. From here on it is the ID.
  const card = kind === 'c' && id && cardID(id) || null
  const board = kind === 'b' && id ? boardID(id) : card ? boardOf(card) : undefined
  const at = closed ? undefined : card && board ? cardPath(card) : board ? boardPath(board) : undefined
  // The code of something new comes a moment later, and an old one is replaced.
  useLayoutEffect(() => { if (at && at !== path.peek()) rename(at) }, [at, id])
  const shown = board ? shownBoard(board).value?.board : undefined
  useLayoutEffect(() => {
    document.documentElement.dataset.c = shown?.color ?? 'blue'
    document.title = shown && !closed ? `${shown.name} · Boardie` : 'Boardie'
  }, [shown?.color, shown?.name, closed])
  useEffect(() => watch(closed ? undefined : board), [closed, board])
  if (closed) return <><Gate at={kind ?? ''} /><Toast /></>
  return (
    <div class="kb">
      {!online.value && <div role="status" class="lost">Connection lost. Editing is paused, and your unsaved text is still here.</div>}
      <Bar board={board} at={kind ?? ''} />
      {(kind === 'c' || kind === 'b') && id && !board ? <Find key={id} id={card ?? id} card={kind === 'c'} /> : board ? <BoardScreen key={board} id={board} card={!!card} /> : kind === 'archive' ? <Archive /> : kind === 'settings' ? <Settings tab={id ?? ''} /> : <BoardsScreen />}
      {card && board && <CardDialog key={card} id={card} board={board} />}
      <Ask />
      <div class="newsat"><Recap /><News /></div>
      <Toast />
    </div>
  )
}

function Find({ id, card }: { id: string; card: boolean }) {
  const [missing, setMissing] = useState(false)
  useEffect(() => { (card ? loadCard : loadBoard)(id).catch(() => setMissing(true)) }, [id])
  return missing ? <main class="page"><div class="wrap"><h1>This {card ? 'card' : 'board'} doesn’t exist</h1><p class="hint big">It may have been deleted. <a href="/">See your boards</a></p></div></main> : <main class="lists"><Wait /></main>
}

function Bar({ board, at }: { board: string | undefined; at: string }) {
  const [keys, setKeys] = useState(false)
  useEffect(() => {
    const key = (e: KeyboardEvent) => {
      if (e.key !== '?' || /^(INPUT|TEXTAREA|SELECT)$/.test((e.target as Element).tagName) || document.querySelector('dialog[open]')) return
      e.preventDefault(); setKeys(true)
    }
    addEventListener('keydown', key)
    return () => removeEventListener('keydown', key)
  }, [])
  const here = (k: string) => at === k ? 'page' as const : undefined
  return (
    <header class="top">
      <a class="home" href="/" aria-label="Boardie, all boards" title="All boards"><Logo />{!board && 'Boardie'}</a>
      {board && <><BoardMenu key={board} id={board} /><State id={board} /></>}
      <div class="gap" />
      <a class="wide" href="/" aria-current={here('')}>Boards</a>
      <a href="/archive" aria-current={here('archive')} onPointerEnter={Archive.preload}>Archive</a>
      <button class="wide" onClick={() => setKeys(true)}>Shortcuts</button>
      <a href="/settings" aria-current={here('settings')} onPointerEnter={Settings.preload}>Settings</a>
      {keys && <Shortcuts close={() => setKeys(false)} />}
    </header>
  )
}

const shortcuts = [['Move between cards', 'Arrow keys'], ['Move the card', 'Shift + arrow keys'], ['Open the card', 'Enter'], ['New card', 'N'], ['Archive the card', 'A'], ['Menu of the card', 'M'], ['Close', 'Esc'], ['Show this list', '?']]
const Shortcuts = ({ close }: { close: () => void }) => (
  <Dialog label="Keyboard shortcuts" width={460} close={close}>
    <div class="head slim"><h2>Keyboard shortcuts</h2><button class="btn sm sec" onClick={close}>Close</button></div>
    <div>{shortcuts.map(([does, key]) => <div class="row tight" key={key}><span class="grow">{does}</span><kbd>{key}</kbd></div>)}</div>
  </Dialog>
)

/** What happened on the board while nobody was looking. */
function Recap() {
  const n = lines.value.length
  const [open, setOpen] = useState(false)
  useEffect(() => { if (!n) setOpen(false) }, [!n])
  return <div>{n > 0 && (
    <section class="news recap" aria-label="While you were away">
      <button class="sum" aria-expanded={open} onClick={() => setOpen(!open)}><b role="status">{plural(n, 'change')} while you were away</b><Down /></button>
      <button class="ico" onClick={dismiss}><Close size={14} label="Dismiss" /></button>
      {open && <RecapList />}
    </section>
  )}</div>
}

/** Says once that there is a new version. Reading about it counts as seen. */
function News() {
  const { update } = session.value, there = path.value === '/settings/updates'
  const seen = () => { run('POST', '/updates/dismiss', { version: update!.version }); session.value = { ...session.value, update: undefined } }
  useEffect(() => { if (update && there) seen() }, [update, there])
  return <div role="status">{update && !there && <div class="news"><p><b>Boardie {update.version} is out</b><a href="/settings/updates">See what’s new</a></p><button class="ico" onClick={seen}><Close size={14} label="Dismiss" /></button></div>}</div>
}

function Toast() {
  const t = shownToast.value
  const el = useRef<HTMLDivElement>(null)
  // As a popover it is also above an open card.
  useLayoutEffect(() => { el.current?.hidePopover?.(); el.current?.showPopover?.() }, [t])
  return <div role="status" aria-live="polite">{t && <div class="toast" popover="manual" ref={el}>{t.at && <State id={t.at} />}<span>{t.text}</span>{t.undo && <button onClick={() => { shownToast.value = null; t.undo!() }}>Undo</button>}</div>}</div>
}
