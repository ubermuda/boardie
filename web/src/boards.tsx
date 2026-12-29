import { signal } from '@preact/signals'
import { useEffect, useRef, useState } from 'preact/hooks'
import { Archive, Eye } from 'lucide'
import { archiveBoard, createBoard, createBoardAs } from './actions'
import { ApiError } from './api'
import { Page } from './bar'
import { goodCode, suggestCode } from './codes'
import { keep, kept } from './drafts'
import { dropped } from './drag'
import { Ordered } from './order'
import { go } from './router'
import { boardPath, canEdit, here, loadBoard, shownBoards, watchBoards } from './store'
import { focus, Heads, icon, others, Opener, plural, question, saving, State, useDraft, useLeave, Wait } from './ui'
import bird from '../node_modules/bird.svg?url'

const Look = icon(Eye, 14), Box = icon(Archive, 18)

/** Asks before a board goes to the archive. `first` runs just before it does. */
export function askArchive(id: string, name: string, first?: () => void) {
  question.value = { title: `Archive ${name}?`, text: 'The board leaves your boards, with everything on it. You can bring it back from the archive.', label: 'Archive', safe: true, yes: () => { first?.(); archiveBoard(id) } }
}

/** Whether the form for a new board is open. */
export const newBoard = signal(false)

export function BoardsScreen() {
  const all = shownBoards.value
  const making = newBoard.value, setMaking = (on: boolean) => { newBoard.value = on }
  const opener = useRef<HTMLButtonElement>(null), close = () => { setMaking(false); opener.current?.focus() }
  useEffect(() => () => setMaking(false), [])
  useEffect(watchBoards, [])
  return (
    <Page><div class="wrap">
      <div class="head"><h1>Your boards</h1><Opener open={making} button={opener} onClick={() => setMaking(!making)}>New board</Opener></div>
      {making && <NewBoard close={close} leave={() => setMaking(false)} />}
      {!all && <Wait />}
      {all?.length === 0 && <div class="empty"><img src={bird} width="210" height="150" alt="" /><h2>Create your first board</h2><p class="hint big">Only you see it, until you share it.<br />Boards that others share with you show up here too.</p></div>}
      {all && <Ordered class="tiles" all={all}>{(b, at) => {
        const n = b.cardsPerList.reduce((t, c) => t + c, 0), early = () => { loadBoard(b.id).catch(() => {}) }
        return (
          <div key={b.id} {...at} class={'spot' + at.class}><a class="tile" draggable={false} data-c={b.color} href={boardPath(b.id)} onClick={(e) => { if (dropped()) e.preventDefault() }} onPointerEnter={early} onFocus={early}>
            <span><span class="thead"><span class="tn">{b.name}</span>{b.people.length > 1 && <Heads people={others(b.people)} />}</span><span class="ts">{plural(b.cardsPerList.length, 'list')}, {plural(n, 'card')}<State id={b.id} /></span>{b.role === 'read' && <span class="tag"><Look />Read-only</span>}</span>
            <span class="bars" aria-hidden="true">{b.cardsPerList.slice(0, 6).map((c, i) => <span key={i} style={`height:${Math.min(76, 12 + c * 17)}px`} />)}</span>
          </a>
            {b.role === 'admin' && <button class="ico" aria-label={`Archive ${b.name}`} data-tip="Archive this board" onClick={(e) => {
              // After a key, the focus goes on to the board next to it.
              const spot = e.currentTarget.parentElement!, near = e.detail ? null : spot.nextElementSibling ?? spot.previousElementSibling
              askArchive(b.id, b.name, () => { if (!e.detail) setTimeout(() => (near?.querySelector('a') ?? opener.current)?.focus()) })
            }}><Box /></button>}
          </div>
        )
      }}</Ordered>}
    </div></Page>
  )
}

function NewBoard({ close, leave }: { close: () => void; leave: () => void }) {
  const [name, setName] = useDraft('n'), [own, setOwn] = useState<string | null>(null)
  const [error, setError] = useState(''), [busy, setBusy] = useState(false)
  const idea = name.trim() ? suggestCode(name, (shownBoards.value ?? []).map((b) => b.code)) : ''
  const code = own?.trim() || undefined
  const form = useLeave<HTMLFormElement>(leave)
  const add = async (e: Event) => {
    e.preventDefault()
    if (busy || !name.trim() || !canEdit()) return
    if (!code) {
      const n = name.trim(), id = createBoard(n, () => { if (kept('n')) return; keep('n', n); newBoard.value = true; if (here.peek().board === id) go('/') })
      setName('')
      return go(boardPath(id))
    }
    if (!goodCode(code)) return setError('Use 2 to 10 letters and digits, starting with a letter.')
    // Another board can have it, also an archived one, so this one waits.
    setBusy(true)
    try { const id = await createBoardAs(name.trim(), code); setName(''); go(boardPath(id)) } catch (e) { setError(e instanceof ApiError ? e.message : 'The server can’t be reached. Try again.'); setBusy(false) }
  }
  return (
    <form class="newb" ref={form} onSubmit={add} onKeyDown={(e) => { if (e.key === 'Escape') close() }}>
      <div class="grow"><label class="l" for="nb">Board name</label><input class="field" id="nb" data-kept ref={focus} maxLength={200} placeholder="For example: Home renovation" value={name} onInput={(e) => setName(e.currentTarget.value)} /></div>
      <div class="short"><label class="l" for="nc">Code</label><input class="field caps" id="nc" maxLength={10} autocomplete="off" autocapitalize="characters" spellcheck={false} placeholder={idea || 'HOME'} aria-invalid={!!error} aria-describedby="nch" value={own ?? idea} onInput={(e) => { setOwn(e.currentTarget.value || null); setError('') }} /></div>
      <button class="btn" type="submit" {...saving(busy)}>Create board</button>
      {error ? <p role="alert" class="alert" id="nch">{error}</p> : <p class="hint" id="nch">{idea || code ? `Cards will be ${(code ?? idea).toUpperCase()}-1, ${(code ?? idea).toUpperCase()}-2, and so on.` : 'The code goes in front of the number of each card, such as HOME-1.'}</p>}
    </form>
  )
}
