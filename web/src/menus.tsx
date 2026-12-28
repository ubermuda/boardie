// What is in the menus of a board: of a card, of a list, and of the board itself. A card has
// one on a right click, after holding it with a finger, or with M when it has the focus.
import type { ComponentChildren } from 'preact'
import { useRef, useState } from 'preact/hooks'
import { Archive, ArrowDownToLine, ArrowLeft, ArrowRight, ArrowUpToLine, Ban, ChevronLeft, ChevronRight, CircleCheck, Clock, Link, Maximize2, Pencil, Share as Out, Users } from 'lucide'
import { archiveCard, archiveList, assignCard, boardColors, listColors, moveCard, moveList, updateBoard, updateList } from './actions'
import { adding, menu } from './board'
import { askArchive } from './boards'
import { cardMenu, Menu } from './cardmenu'
import { dropped } from './drag'
import { recall, recent } from './recap'
import { go } from './router'
import { cardPath, mine, problem, role, run, session, shownAgents, type ShownBoard } from './store'
import { copy, toast } from './toast'
import type { ActorRef, Card, List, Member } from './types'
import { By, Edit, Fold, icon, Join, nameOf, Pop, question, Seg, State } from './ui'

const Finished = icon(CircleCheck), Past = icon(Clock), Give = icon(Out), Group = icon(Users), Left = icon(ArrowLeft)
const Open = icon(Maximize2), Rename = icon(Pencil), Move = icon(ArrowRight), Top = icon(ArrowUpToLine), Bottom = icon(ArrowDownToLine), Box = icon(Archive), More = icon(ChevronRight), Nobody = icon(Ban)
export const Back = icon(ChevronLeft), Copy = icon(Link)

export const copyLink = (id: string) => copy(location.origin + cardPath(id)).then(() => toast('Link copied', 'link'), () => { problem.value = 'The link couldn’t be copied. Open the card and copy its address.' })

export const keyOf = (a: ActorRef | undefined) => a?.agentId ?? a?.personId ?? ''
/** Who a card can be assigned to: people first, then the agents of whoever is asking. Nothing when it can only be themselves. */
export function assignees(c: Card, people: Member[]) {
  const a = c.assignee, me = session.value.person!
  const all: ActorRef[] = [
    ...people.map((p) => ({ automated: false, name: p.name, personId: p.id, color: p.color, picture: p.picture })).sort((x, y) => +mine(y) - +mine(x)),
    ...(shownAgents.value ?? []).map((g) => ({ automated: true, name: g.name, personId: me.id, for: me.name, agentId: g.id, color: g.color, icon: g.icon })),
  ]
  if (!a && all.length < 2) return null
  // Somebody else's agent, which only they can choose.
  if (a && !all.some((x) => keyOf(x) === keyOf(a))) all.push(a)
  const option = (x: ActorRef | undefined, name: string, face: ComponentChildren, apart: boolean) => ({ id: keyOf(x), name, face: <span class="to">{face}</span>, apart, pick: () => { assignCard(c.id, x) } })
  return [...all.map((x, i) => option(x, nameOf(x) === 'You' ? `${x.name} (you)` : nameOf(x), <By a={x} />, x.automated && !!i && !all[i - 1]!.automated)), ...(a ? [option(undefined, 'Nobody', <Nobody />, true)] : [])]
}

export function CardMenu({ b, rename, follow }: { b: ShownBoard; rename: (id: string) => void; follow: (id: string) => void }) {
  const m = cardMenu.value
  const list = m && b.lists.find((l) => b.seen.get(l.id)!.some((c) => c.id === m.id))
  // Somebody else can archive the card meanwhile.
  return list ? <Shown key={`${m.id} ${m.x} ${m.y}`} b={b} list={list.id} m={m} rename={rename} follow={follow} /> : null
}

function Shown({ b, list, m, rename, follow }: { b: ShownBoard; list: string; m: NonNullable<typeof cardMenu.value>; rename: (id: string) => void; follow: (id: string) => void }) {
  const { id } = m, cards = b.seen.get(list)!, i = cards.findIndex((c) => c.id === id)
  const [sub, setSub] = useState<{ what: 'Assign to' | 'Move to'; x: number; y: number; other: number; keys: boolean } | null>(null)
  const parent = useRef<HTMLButtonElement | null>(null), timer = useRef(0)
  const close = (stay = !m.finger) => { cardMenu.value = null; if (stay) document.querySelector<HTMLElement>(`[data-card="${id}"]`)?.focus({ preventScroll: true }) }
  const pick = (act: () => void) => () => { close(); act() }
  const move = (to: string, index: number) => () => {
    // The mouse stays where it was, to go on with the next card. The browser scrolls along with a card that has the focus.
    close(m.keys)
    if (m.keys) follow(id)
    moveCard(b.board.id, id, to, index, !!b.lists.find((l) => l.id === to)?.collapsed)
  }
  const next = (what: 'Assign to' | 'Move to', el: HTMLButtonElement, keys: boolean) => { clearTimeout(timer.current); parent.current = el; const r = el.getBoundingClientRect(); setSub({ what, x: r.right + 2, y: r.top - 7, other: r.left - 2, keys }) }
  // The pointer may cross other items on its way to the second menu.
  const elsewhere = () => { clearTimeout(timer.current); timer.current = window.setTimeout(() => setSub(null), 220) }
  const back = () => { setSub(null); parent.current?.focus() }
  const item = (Icon: typeof Open, text: string, act: () => void, off = false) => <button class="item" role="menuitem" disabled={off} onClick={act} onPointerEnter={elsewhere}><Icon />{text}</button>
  const deeper = (Icon: typeof Open, what: 'Assign to' | 'Move to') => <button class="item" role="menuitem" aria-haspopup="menu" aria-expanded={sub?.what === what} onPointerEnter={(e) => { if (e.pointerType !== 'touch') next(what, e.currentTarget, false) }} onClick={(e) => next(what, e.currentTarget, !e.detail)}
    onKeyDown={(e) => { if (e.key === 'ArrowRight') { e.preventDefault(); next(what, e.currentTarget, true) } }}><Icon />{what}<More /></button>
  const paged = !!m.finger && !!sub, card = cards[i]!, people = assignees(card, b.people)
  const to = sub?.what === 'Assign to' ? people?.map((o) => <button key={o.id} class="item" role="menuitemradio" aria-checked={o.id === keyOf(card.assignee)} data-first={o.id === keyOf(card.assignee) ? '' : undefined} data-apart={o.apart} onClick={pick(o.pick)}>{o.face}<span class="cut">{o.name}</span></button>) : b.lists.map((l) => <button key={l.id} class="item" role="menuitem" disabled={l.id === list} onClick={move(l.id, -1)}><span class="dot" data-lc={l.color} /><span class="cut">{l.name}</span></button>)
  return (
    <div class="veil" onClickCapture={(e) => { if (dropped()) e.stopPropagation() }} onClick={(e) => { if (e.target === e.currentTarget) close() }}
      onContextMenu={(e) => {
        e.preventDefault()
        if (e.target !== e.currentTarget) return
        const under = document.elementsFromPoint(e.clientX, e.clientY).map((x) => x.closest<HTMLElement>('[data-card]')).find(Boolean)
        if (under) cardMenu.value = { id: under.dataset.card!, x: e.clientX, y: e.clientY, keys: false }
        else close()
      }}>
      {/* A phone has no room for two menus next to each other, so there the second one is another page. */}
      <Menu x={m.x} y={m.y} page={paged} label={paged ? sub!.what : card.title} take={m.finger ? 'menu' : true} close={paged ? back : close}>
      {role.value === 'read' ? <>{item(Open, 'Open', pick(() => go(cardPath(id))))}{item(Copy, 'Copy link', pick(() => copyLink(id)))}</> : paged ? <>{item(Back, 'Back', back)}{to}</> : <>
        {item(Open, 'Open', pick(() => go(cardPath(id))))}
        {item(Rename, 'Rename', pick(() => rename(id)))}
        {people && deeper(Join, 'Assign to')}
        {deeper(Move, 'Move to')}
        {item(Top, 'Move to top', move(list, 0), i === 0)}
        {item(Bottom, 'Move to bottom', move(list, -1), i === cards.length - 1)}
        {item(Copy, 'Copy link', pick(() => copyLink(id)))}
        {item(Box, 'Archive', pick(() => { question.value = { title: 'Archive this card?', text: 'It leaves the board. You can bring it back from the archive.', label: 'Archive', safe: true, yes: () => archiveCard(b.board.id, id) } }))}
      </>}
      </Menu>
      {sub && !m.finger && <div class="sub" onPointerEnter={() => clearTimeout(timer.current)}>
        <Menu key={sub.what + sub.keys} x={sub.x} y={sub.y} other={sub.other} label={sub.what} take={sub.keys} close={back}>
          {to}
        </Menu>
      </div>}
    </div>
  )
}

export function ListMenu({ list: l, index, last, collapse }: { list: List; index: number; last: boolean; collapse: (e: MouseEvent) => void }) {
  const close = () => { menu.value = null }
  const enter = (e: { key: string; currentTarget: HTMLInputElement }) => { if (e.key === 'Enter') { e.currentTarget.blur(); close() } }
  const typedNumber = (e: { currentTarget: HTMLInputElement }) => Math.min(9999, Math.max(0, parseInt(e.currentTarget.value, 10) || 0))
  return (
    <Pop close={close} style="top:48px;right:6px;width:268px">
      <p class="lab">Color</p>
      <div class="sws">{listColors.map((c) => <button key={c} class="sw" data-lc={c} aria-label={c === 'none' ? 'No color' : c} aria-pressed={l.color === c} onClick={() => updateList(l.id, { color: c })}>{c === 'none' ? '–' : ''}</button>)}</div>
      <label class="l" for="limit">Card limit</label>
      <input class="field" id="limit" type="number" min="0" inputMode="numeric" placeholder="No limit" defaultValue={l.cardLimit ? String(l.cardLimit) : ''}
        onKeyDown={enter}
        onChange={(e) => { const n = typedNumber(e); if (n !== l.cardLimit) updateList(l.id, { cardLimit: n }) }} />
      <p class="hint" style="margin:6px 0 14px">Past the limit the list is outlined. You can still add cards.</p>
      <label class="l" for="last">Show only the last</label>
      <div class="last">
        <input class="field" id="last" type="number" min="0" inputMode="numeric" placeholder="All" defaultValue={l.showLast ? String(l.showLast) : ''} onKeyDown={enter} onChange={(e) => { const n = typedNumber(e); if (n !== l.showLast) updateList(l.id, { showLast: n }) }} />
        <Seg label="Count" options={[{ id: 'cards', label: 'Cards' }, { id: 'days', label: 'Days' }]} value={l.showDays ? 'days' : 'cards'} pick={(id) => updateList(l.id, { showDays: id === 'days' })} />
      </div>
      <p class="hint" style="margin:6px 0 8px">Older cards are hidden, not archived.</p>
      <button class="item" role="switch" aria-checked={l.done} onClick={() => updateList(l.id, { done: !l.done })}><Finished />Cards here are done<span class="switch"><span /></span></button>
      <p class="hint" style="margin:2px 0 8px">They no longer wait in “For you”.</p>
      <div class="abreast">
        <button class="item" disabled={!index} onClick={() => moveList(l.boardId, l.id, index - 1)}><Left />Move left</button>
        <button class="item" disabled={last} onClick={() => moveList(l.boardId, l.id, index + 1)}><Move />Move right</button>
        <button class="item" onClick={collapse}><Fold size={16} />Collapse</button>
        <button class="item" onClick={() => { close(); question.value = { title: `Archive ${l.name}?`, text: 'The list and its cards leave the board. You can bring them back from the archive.', label: 'Archive', safe: true, yes: () => { if (adding.peek() === l.id) adding.value = null; archiveList(l.boardId, l.id) } } }}><Box />Archive list</button>
      </div>
    </Pop>
  )
}

/** What opens under the name of the board in the bar. `soon` gets the window to share it before the click. */
export function BoardPanel({ id, b, admin, close, share, soon }: { id: string; b: ShownBoard['board']; admin: boolean; close: () => void; share: () => void; soon: () => void }) {
  return (
    <Pop close={close}>
      {admin && <><label class="l" for="bname">Board name</label>
      <Edit id="bname" held={id} value={b.name} maxLength={200} save={(name) => updateBoard(id, { name })} />
      <label class="l" for="bcode" style="margin-top:14px">Code<State id={'code:' + id} /></label>
      <Edit id="bcode" held={'code:' + id} class="field caps" value={b.code} maxLength={10} autocomplete="off" autocapitalize="characters" spellcheck={false} aria-describedby="bcodeh" save={(code) => run('PATCH', '/boards/' + id, { code }, 'code:' + id)} />
      <p class="hint" id="bcodeh" style="margin:6px 0 0">Cards are {b.code || 'HOME'}-1, {b.code || 'HOME'}-2, and so on. After a change, old links keep working.</p>
      <p class="lab" style="margin-top:14px">Color</p>
      <div class="sws wide">{boardColors.map((c) => <button key={c} class="sw" data-c={c} style="background:var(--t)" aria-label={c} aria-pressed={b.color === c} onClick={() => updateBoard(id, { color: c })} />)}</div></>}
      <button class="item" onPointerEnter={soon} onClick={share}>{admin ? <><Give />Share</> : <><Group />Who is on this board</>}</button>
      <button class="item" onClick={() => { close(); if (!recent.value) recall() }}><Past />Recent changes</button>
      {admin && <button class="item" onClick={() => { close(); askArchive(id, b.name, () => { history.pushState({ inApp: true }, '', '/'); dispatchEvent(new PopStateEvent('popstate')) }) }}><Box />Archive this board</button>}
    </Pop>
  )
}
