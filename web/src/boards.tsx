import { useEffect, useState } from 'preact/hooks'
import { createBoard } from './actions'
import { boardPath, go } from './router'
import { canEdit, loadBoard, shownBoards, watchBoards } from './store'
import { focus, plural, Plus, State, useLeave, Wait } from './ui'

export function BoardsScreen() {
  const all = shownBoards.value
  const [making, setMaking] = useState(false)
  useEffect(watchBoards, [])
  return (
    <main class="page"><div class="wrap">
      <div class="head"><h1>Your boards</h1><button class="btn" onClick={() => setMaking(true)}><Plus />New board</button></div>
      {making && <NewBoard close={() => setMaking(false)} />}
      {!all && <Wait />}
      {all?.length === 0 && !making && <div class="empty"><h2>Create your first board</h2><p class="hint big">It starts with three lists: To do, Doing and Done.</p></div>}
      <div class="tiles">{all?.map((b) => {
        const n = b.cardsPerList.reduce((t, c) => t + c, 0), early = () => { loadBoard(b.id).catch(() => {}) }
        return (
          <a key={b.id} class="tile" data-c={b.color} href={boardPath(b.id)} onPointerEnter={early} onFocus={early}>
            <span><span class="tn">{b.name}</span><span class="ts">{plural(b.cardsPerList.length, 'list')}, {plural(n, 'card')}</span></span>
            <State id={b.id} /><span class="bars" aria-hidden="true">{b.cardsPerList.slice(0, 6).map((c, i) => <span key={i} style={`height:${Math.min(76, 12 + c * 17)}px`} />)}</span>
          </a>
        )
      })}</div>
    </div></main>
  )
}

function NewBoard({ close }: { close: () => void }) {
  const [name, setName] = useState('')
  const form = useLeave<HTMLFormElement>(close)
  const add = (e: Event) => {
    e.preventDefault()
    if (name.trim() && canEdit()) go(boardPath(createBoard(name.trim())))
  }
  return (
    <form class="newb" ref={form} onSubmit={add} onKeyDown={(e) => { if (e.key === 'Escape') close() }}>
      <div class="grow"><label class="l" for="nb">Board name</label><input class="field" id="nb" ref={focus} maxLength={200} placeholder="For example: Home renovation" value={name} onInput={(e) => setName(e.currentTarget.value)} /></div>
      <button class="btn" type="submit">Create board</button><button class="btn sec" type="button" onClick={close}>Cancel</button>
    </form>
  )
}
