// The menus on the bird and on one's own face, and the form for a new board. They load after the first screen.
import { useEffect, useState } from 'preact/hooks'
import { Archive, LayoutGrid, SquareUserRound } from 'lucide'
import { createBoard, createBoardAs } from './actions'
import { ApiError } from './api'
import { find, Look } from './app'
import { Bar } from './bar'
import { Mark, newBoard, Views } from './boards'
import { boxOf, Menu } from './cardmenu'
import { goodCode, suggestCode } from './codes'
import { keep, kept } from './drafts'
import { dropped } from './drag'
import { Flake, leave as signOut, Out, Switch } from './me'
import { calm } from './motion'
import { Ordered } from './order'
import { go, path } from './router'
import { boardPath, canEdit, here, loadBoard, openView, session, shownBoards, viewPath, watchBoards } from './store'
import { season, seasonal, snowing, toggleSnow } from './seasons'
import { Waiting } from './switcher'
import { phone } from './theme'
import type { View } from './types'
import { Cog, focus, icon, Mug, Plus, saving, useDraft, useLeave } from './ui'

const All = icon(LayoutGrid), Box = icon(Archive), You = icon(SquareUserRound)

export function Boards({ board, at, keys, close, leave }: { board: string | undefined; at: HTMLElement; keys: boolean; close: () => void; leave: () => void }) {
  const all = shownBoards.value ?? [], r = boxOf(at), open = openView.value?.id
  // B and then Enter goes to the next board, and from the last one to the first.
  const next = all[(all.findIndex((b) => b.id === board) + 1) % all.length]?.id
  useEffect(watchBoards, [])
  return (
    <div class="veil" onClick={(e) => { if (e.target === e.currentTarget && !dropped()) close() }}>
      <Menu under={r} label="Boards" take={keys || 'menu'} close={close}>
        {all.length > 0 && <><Ordered class="some" all={all}>{(b, at) => {
          const early = () => { loadBoard(b.id).catch(() => {}) }, some = b.views.length > 0
          const row = (v?: View, its?: { class: string }) => <a key={v?.id ?? b.id} {...its} class={'item' + (its?.class ?? '')} draggable={false} role="menuitem" href={v ? viewPath(b.id, v) : boardPath(b.id)} data-first={!v && b.id === next ? '' : undefined} aria-current={b.id === board && open === v?.id ? 'page' : undefined} onClick={(e) => { dropped() ? e.preventDefault() : leave() }} onPointerEnter={early} onFocus={early}>{v ? <span class="vi" data-c={b.color}><Mark /></span> : <span class="dot" data-c={b.color} />}<span class="cut">{v ? v.name : some ? 'All cards' : b.name}</span></a>
          return some ? <div key={b.id} {...at} class={'msec' + at.class} role="group" aria-label={b.name}><div class="gh">{b.name}</div>{row()}<Views b={b}>{row}</Views></div> : row(undefined, at)
        }}</Ordered><hr /><Bar /></>}
        <button class="item" role="menuitem" onClick={() => { leave(); if (canEdit()) { newBoard.value = true; go('/') } }}><Plus />New board</button>
        <button class="item pulls" role="menuitem" onClick={() => { leave(); find() }}><Look size={16} />Search</button>
        <a class="item" role="menuitem" href="/for-you" aria-current={path.value === '/for-you' ? 'page' : undefined} onClick={leave}><You />For you<Waiting /></a>
        <a class="item" role="menuitem" href="/" onClick={leave}><All />All boards</a>
        <a class="item" role="menuitem" href="/archive" aria-current={path.value === '/archive' ? 'page' : undefined} onClick={leave}><Box />Archive</a>
      </Menu>
    </div>
  )
}

export function NewBoard({ close, leave }: { close: () => void; leave: () => void }) {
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

/** What a click on one's own face in the bar opens. */
export function MeMenu({ at, keys, here, close }: { at: HTMLElement; keys: boolean; here: 'page' | undefined; close: () => void }) {
  const { person, picks } = session.value, r = boxOf(at)
  return <div class="veil" onClick={(e) => { if (e.target === e.currentTarget) close() }}>
    <Menu under={r} x={r.right - 232} other={r.right} width={232} label="You" take={keys || 'menu'} close={close}>
      <div class="whoami"><Mug p={person!} class="s40" /><div><div class="strong">{person!.name}</div><div class="hint">{picks ? 'On this device' : 'Signed in'}</div></div></div>
      <a class="item" role="menuitem" data-apart href="/settings" aria-current={here} onClick={close}><Cog />Settings</a>
      {/* The bar of a phone has no room for it. The menu stays open, to show that it is on. */}
      {phone.matches && seasonal.value && !season() && !calm.matches && <button class="item" role="menuitemcheckbox" aria-checked={snowing.value} onClick={toggleSnow}><Flake />Snow<span class="switch"><span /></span></button>}
      <button class="item" role="menuitem" onClick={() => { close(); signOut() }}>{picks ? <><Switch />Switch person</> : <><Out />Sign out</>}</button>
    </Menu>
  </div>
}
