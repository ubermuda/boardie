// Search on all boards. It stays while a card from it is open, so closing that leads back to it.
import { Archive, Search as Glass } from 'lucide'
import { signal } from '@preact/signals'
import { useEffect, useLayoutEffect, useRef } from 'preact/hooks'
import { ApiError, get } from './api'
import { go, path } from './router'
import { expectCard, here, shownBoards, until, watchBoards } from './store'
import type { Found, FoundCard } from './types'
import { parts } from './words'
import { By, Check, Close, icon, nameOf, Text } from './ui'

const Look = icon(Glass, 20), Box = icon(Archive)

/** They outlive the window: opening it again continues with the last words. `at` is the card that is selected, or the first. */
const text = signal(''), old = signal(false), at = signal('')
const answer = signal<{ to: string; words: string; found: Found; old: FoundCard[]; problem?: string } | null>(null)
const waits = signal(false)
let asking = false, first: string | undefined

/** One request at a time. What was typed meanwhile is asked for after it. */
async function ask(again = false) {
  if (asking) return
  asking = true
  for (;;) {
    const words = text.peek().trim().replace(/\s+/g, ' '), to = JSON.stringify([words, old.peek(), first])
    if (!words) { answer.value = null; break }
    if (to === answer.peek()?.to && !again) break
    again = false
    waits.value = true
    const url = `/cards?text=${encodeURIComponent(words)}${first ? '&first=' + first : ''}`
    await until(async () => {
      try {
        const found = await get<Found>(url)
        answer.value = { to, words, found, old: old.peek() && found.archived ? (await get<Found>(url + '&archived=true')).cards : [] }
      } catch (e) {
        if (!(e instanceof ApiError) || e.status >= 500) throw e
        answer.value = { to, words, found: { cards: [], more: false }, old: [], problem: e.message }
      }
    })
  }
  asking = waits.value = false
}

const pick = (c: FoundCard) => { at.value = c.id; expectCard(c.id) }

const Marked = ({ text, words }: { text: string; words: string }) => <>{parts(text, words).map((x, i) => i % 2 ? <mark key={i}>{x}</mark> : x)}</>

function Hit({ c, on, words, gone }: { c: FoundCard; on: boolean; words: string; gone?: boolean }) {
  const f = c.found
  return (
    <a class={'hit' + (gone ? ' gone' : '')} href={'/b/' + c.code} role="option" id={'hit' + c.id} tabIndex={-1} aria-selected={on} onPointerMove={on ? undefined : () => pick(c)}>
      <span class="title"><Marked text={c.title} words={words} /></span>
      {gone ? <span class="in"><span class="dot" data-c={shownBoards.value?.find((b) => b.id === c.boardId)?.color} />{c.boardName}</span> : <span class="at" data-lc={c.listColor}>{c.listName}</span>}
      {f && <span class="where">{f.author ? <By a={f.author} /> : f.in === 'item' ? <Check /> : <Text />}<span class="cut">{f.author && <>{nameOf(f.author)}: </>}<Marked text={f.text} words={words} /></span></span>}
    </a>
  )
}

/** `from` is the page it was opened on. On another one a card from it is open, and it waits out of sight. */
export function Search({ from, board, close }: { from: string; board: string | undefined; close: () => void }) {
  const el = useRef<HTMLDialogElement>(null), box = useRef<HTMLDivElement>(null), list = useRef<HTMLDivElement>(null), field = useRef<HTMLInputElement>(null)
  const a = answer.value, shown = path.value === from, left = useRef({ top: 0, high: 0, back: false }), before = useRef(document.activeElement), pressed = useRef(false), moved = useRef(false)
  useEffect(watchBoards, [])
  useEffect(() => () => (before.current as HTMLElement | null)?.focus?.({ preventScroll: true }), [])
  // With J and K it can have become another card than the one that was opened.
  const card = here.value.card
  if (!shown && card) at.value = card
  useLayoutEffect(() => {
    if (!shown) return
    const d = el.current!, was = left.current
    d.classList.toggle('back', was.back)
    d.showModal()
    field.current!.focus()
    if (was.back) { list.current?.scrollTo(0, was.top); see() }
    else { field.current!.select(); first = board }
    ask(true)
    return () => { was.back = true; d.close() }
  }, [shown])
  // What was found is another height.
  useLayoutEffect(() => {
    const b = box.current!, high = b.offsetHeight, was = left.current.high
    left.current.high = high
    if (was && high && was !== high && !matchMedia('(prefers-reduced-motion: reduce)').matches) b.animate({ height: [was + 'px', high + 'px'] }, { duration: 180, easing: 'cubic-bezier(.2, .8, .2, 1)' })
  }, [a])

  const groups = new Map<string, FoundCard[]>()
  for (const c of a?.found.cards ?? []) groups.set(c.boardId, [...groups.get(c.boardId) ?? [], c])
  const all = [...groups.values()].flat(), both = [...all, ...a?.old ?? []], now = both.find((c) => c.id === at.value) ?? both[0], n = a?.found.archived
  const see = () => list.current?.querySelector('[aria-selected=true]')?.scrollIntoView({ block: 'nearest' })
  useLayoutEffect(() => { if (moved.current) see(); moved.current = false }, [at.value])
  const open = (e: MouseEvent) => {
    const a = (e.target as Element).closest('a')
    if (!a || e.metaKey || e.ctrlKey || e.shiftKey || e.altKey) return
    e.preventDefault()
    a.pathname === from ? close() : go(a.pathname, false, { ids: both.map((c) => c.id), list: 'the results', old: true })
  }
  const key = (e: KeyboardEvent) => {
    const by = { ArrowDown: 1, ArrowUp: -1 }[e.key]
    if (e.isComposing) return
    if (by && now) { e.preventDefault(); moved.current = true; pick(both[(both.indexOf(now) + by + both.length) % both.length]!) }
    else if (e.key === 'Enter') { e.preventDefault(); list.current?.querySelector('[aria-selected=true]')?.dispatchEvent(new MouseEvent('click', { bubbles: true, cancelable: true, metaKey: e.metaKey, ctrlKey: e.ctrlKey })) }
  }
  return (
    <dialog ref={el} class="over find" aria-label="Search" onCancel={(e) => { e.preventDefault(); close() }} onPointerDown={(e) => { pressed.current = e.target === e.currentTarget }} onClick={(e) => { if (e.target === e.currentTarget && pressed.current ) close(); else open(e) }}>
      <div class="dlg" ref={box}>
        <div class="ask">
          {waits.value ? <span class="mark" data-s="saving" /> : null}<Look />
          <input ref={field} type="text" enterkeyhint="go" autocomplete="off" maxLength={200} role="combobox" aria-expanded={!!now} aria-controls="hits" aria-activedescendant={now && 'hit' + now.id} aria-label="Search all boards" placeholder="Search all boards" data-kept value={text.value}
            onInput={(e) => { text.value = e.currentTarget.value; at.value = ''; list.current?.scrollTo(0, 0); ask() }} onKeyDown={key} />
          <button class="ico" onClick={close}><Close label="Close" /></button>
        </div>
        {a && <div class="found" ref={list} onScroll={(e) => { if (shown) left.current.top = e.currentTarget.scrollTop }}>
          <div id="hits" role="listbox" aria-label="Cards">
            {[...groups].map(([id, cards]) => { const b = shownBoards.value?.find((b) => b.id === id); return (
              <section key={id} role="group" aria-label={cards[0]!.boardName}><h2><span class="dot" data-c={b?.color} />{cards[0]!.boardName}{id === first && <small>This board</small>}</h2>{cards.map((c) => <Hit key={c.id} c={c} on={c === now} words={a.words} />)}</section>
            ) })}
            {a.found.more && <p class="hint">There are more. Use more words to find them.</p>}
            {!all.length && <p class="nil" role="status">{a.problem ?? <>No card has <b>“{a.words}”</b>.</>}</p>}
            {n && <button class="item" aria-expanded={old.value} onClick={() => { old.value = !old.value; field.current!.focus(); ask() }}><Box />{old.value ? 'Hide archived cards' : `${n}${all.length ? ' more' : ''} in the archive`}</button>}
            {a.old.map((c) => <Hit key={c.id} c={c} on={c === now} words={a.words} gone />)}
          </div>
        </div>}
      </div>
    </dialog>
  )
}
