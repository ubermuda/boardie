// What is in the menus of a board: of a card, of a list, and of the board itself. A card has
// one on a right click, after holding it with a finger, or with M when it has the focus.
import type { ComponentChildren } from 'preact'
import { useEffect, useRef, useState } from 'preact/hooks'
import { Archive, ArrowDownToLine, ArrowLeft, ArrowRight, ArrowUpToLine, Ban, ChevronLeft, ChevronRight, CircleCheck, GripVertical, Clock, Link, Maximize2, Pencil, Share as Out, Trash, Users } from 'lucide'
import { agentRef, archiveCard, archiveList, assignCard, boardColors, listColors, moveCard, moveList, refTo, updateBoard, updateList } from './actions'
import { adding, menu, trying } from './board'
import { askArchive } from './boards'
import { Calendar } from './calendar'
import { cardMenu, Menu } from './cardmenu'
import { drag, dropped, over } from './drag'
import { today } from './due'
import { keyOf } from './filters'
import { BoardLabels, glide, Tag } from './label'
import { Ordered } from './order'
import { recall, recent } from './recap'
import { go } from './router'
import { boardPath, cardPath, mine, openView, problem, role, run, session, shownAgents, type ShownBoard } from './store'
import { copy, toast } from './toast'
import type { ActorRef, Card, List, Member, View } from './types'
import { By, Check, Clip, Cog, Day, Edit, focus, Fold, icon, Join, nameOf, Pop, question, Seg, Signs, Speech, State, Tags, Text } from './ui'
import { deleteView, renameView, taken } from './views'

const Bin = icon(Trash), Finished = icon(CircleCheck), Past = icon(Clock), Give = icon(Out), Group = icon(Users), Left = icon(ArrowLeft)
const Open = icon(Maximize2), Rename = icon(Pencil), Move = icon(ArrowRight), Top = icon(ArrowUpToLine), Bottom = icon(ArrowDownToLine), Box = icon(Archive), More = icon(ChevronRight), Nobody = icon(Ban), Grip = icon(GripVertical)
export const Back = icon(ChevronLeft), Copy = icon(Link)

export const copyLink = (id: string) => copy(location.origin + cardPath(id)).then(() => toast('Link copied', 'link'), () => { problem.value = 'The link couldn’t be copied. Open the card and copy its address.' })

/** Who a card can be assigned to: people first, then the agents of whoever is asking. Nothing when it can only be themselves. */
export function assignees(c: Card, people: Member[]) {
  const a = c.assignee
  const all: ActorRef[] = [
    ...people.map(refTo).sort((x, y) => +mine(y) - +mine(x)),
    ...(shownAgents.value ?? []).map(agentRef),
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

type Sub = 'Assign to' | 'Due date' | 'Move to'
function Shown({ b, list, m, rename, follow }: { b: ShownBoard; list: string; m: NonNullable<typeof cardMenu.value>; rename: (id: string) => void; follow: (id: string) => void }) {
  const { id } = m, cards = b.seen.get(list)!, i = cards.findIndex((c) => c.id === id)
  const [sub, setSub] = useState<{ what: Sub; x: number; y: number; other: number; keys: boolean } | null>(null)
  const parent = useRef<HTMLButtonElement | null>(null), timer = useRef(0), busy = useRef(false)
  const close = (stay = !m.finger) => { cardMenu.value = null; if (stay) document.querySelector<HTMLElement>(`[data-card="${id}"]`)?.focus({ preventScroll: true }) }
  const pick = (act: () => void) => () => { close(); act() }
  const move = (to: string, index: number) => () => {
    // The mouse stays where it was, to go on with the next card. The browser scrolls along with a card that has the focus.
    close(m.keys)
    if (m.keys) follow(id)
    moveCard(b.board.id, id, to, index, !!b.lists.find((l) => l.id === to)?.collapsed)
  }
  const next = (what: Sub, el: HTMLButtonElement, keys: boolean) => { busy.current = false; clearTimeout(timer.current); parent.current = el; const r = el.getBoundingClientRect(); setSub({ what, x: r.right + 2, y: r.top - 7, other: r.left - 2, keys }) }
  // The pointer may cross other items on its way to the second menu. A day that was picked there isn't lost that way.
  const elsewhere = () => { clearTimeout(timer.current); if (!busy.current) timer.current = window.setTimeout(() => setSub(null), 220) }
  const back = () => { setSub(null); parent.current?.focus() }
  const item = (Icon: typeof Open, text: string, act: () => void, off = false) => <button class="item" role="menuitem" disabled={off} onClick={act} onPointerEnter={elsewhere}><Icon />{text}</button>
  const deeper = (Icon: typeof Open, what: Sub) => <button class="item" role="menuitem" aria-haspopup={what === 'Due date' ? 'dialog' : 'menu'} aria-expanded={sub?.what === what} onPointerEnter={(e) => { if (e.pointerType !== 'touch' && !busy.current) next(what, e.currentTarget, false) }} onClick={(e) => next(what, e.currentTarget, !e.detail)}
    onKeyDown={(e) => { if (e.key === 'ArrowRight') { e.preventDefault(); next(what, e.currentTarget, true) } }}><Icon />{what}<More /></button>
  const paged = !!m.finger && !!sub, card = cards[i]!, people = assignees(card, b.people)
  const dates = sub?.what === 'Due date'
  const to = dates ? <Calendar c={card} close={close} /> : sub?.what === 'Assign to' ? people?.map((o) => <button key={o.id} class="item" role="menuitemradio" aria-checked={o.id === keyOf(card.assignee)} data-first={o.id === keyOf(card.assignee) ? '' : undefined} data-apart={o.apart} onClick={pick(o.pick)}>{o.face}<span class="cut">{o.name}</span></button>) : b.lists.map((l) => <button key={l.id} class="item" role="menuitem" disabled={l.id === list} onClick={move(l.id, -1)}><span class="dot" data-lc={l.color} /><span class="cut">{l.name}</span></button>)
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
      <Menu x={m.x} y={m.y} page={paged} label={paged ? sub!.what : card.title} take={m.finger ? 'menu' : true} dialog={paged && dates} close={paged ? back : close}>
      {role.value === 'read' ? <>{item(Open, 'Open', pick(() => go(cardPath(id))))}{item(Copy, 'Copy link', pick(() => copyLink(id)))}</> : paged ? <>{item(Back, 'Back', back)}{to}</> : <>
        {item(Open, 'Open', pick(() => go(cardPath(id))))}
        {item(Rename, 'Rename', pick(() => rename(id)))}
        {people && deeper(Join, 'Assign to')}
        {deeper(Day, 'Due date')}
        {deeper(Move, 'Move to')}
        {item(Top, 'Move to top', move(list, 0), i === 0)}
        {item(Bottom, 'Move to bottom', move(list, -1), i === cards.length - 1)}
        {item(Copy, 'Copy link', pick(() => copyLink(id)))}
        {item(Box, 'Archive', pick(() => { question.value = { title: 'Archive this card?', text: 'It leaves the board. You can bring it back from the archive.', label: 'Archive', safe: true, yes: () => archiveCard(b.board.id, id) } }))}
      </>}
      </Menu>
      {sub && !m.finger && <div class="sub" onPointerEnter={() => clearTimeout(timer.current)} onPointerDown={() => { busy.current = dates }}>
        <Menu key={sub.what + sub.keys} x={sub.x} y={sub.y} other={sub.other} label={sub.what} take={sub.keys} dialog={dates} close={back}>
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
    <Pop close={close} style="top:calc(46px + var(--gap));right:6px;width:268px">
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

const fronts = { description: ['Description', Text], checklist: ['Checklist', Check], comments: ['Comments', Speech], attachments: ['Attachments', Clip], due: ['Due date', Day] } as const

/** What cards show on a board, and in which order. It shows at once, also while something is dragged. */
function CardFront({ id, b, back }: { id: string; b: ShownBoard['board']; back: () => void }) {
  const all = b.cardFront.split(' '), key = (x: string) => x.replace('-', '') as keyof typeof fronts
  const save = (to: string[]) => updateBoard(id, { cardFront: to.join(' ') })
  const tags = (up: boolean) => b.labelPlace === (up ? 'above' : 'under') && <Tags all={['outdoors', 'season:summer']} colors="green orange" up={up} />
  const placed = (what: string, index: number) => { const x = all.find((y) => key(y) === what)!, rest = all.filter((y) => y !== x); rest.splice(index, 0, x); return rest }
  const d = drag.value, now = (d && over.value ? placed(d.id, over.value.index) : all).join(' ')
  useEffect(() => { trying.value = now }, [now])
  useEffect(() => () => { trying.value = '' }, [])
  return <>
    <button class="item" style="margin:-5px 0 7px" ref={focus} onClick={back}><Back />Back</button>
    <p class="lab">What cards show</p>
    <div class="try"><div class="card">{tags(true)}<span class="title">Plan the summer party</span>{tags(false)}<Signs front={now} due c={{ id: '', hasDescription: true, itemsDone: 1, itemsTotal: 2, comments: 3, attachments: 1, due: today.value, assignee: { ...session.value.person!, personId: session.value.person!.id, automated: false } }} /></div></div>
    <Ordered class="sgs" all={all.map((x) => ({ id: key(x), name: fronts[key(x)][0], on: key(x) === x }))} move={(what, index) => save(placed(what, index))}>{({ id: what, name, on }, { class: c, ...at }) => {
      const Icon = fronts[what][1]
      return <div key={what} {...at} class={'sg' + c}>
        <button class="grip" aria-label={`Move ${name}`} aria-description="Use the arrow keys"><Grip /></button>
        <button class="item" role="switch" aria-checked={on} onClick={() => { if (!dropped()) { glide(); save(all.map((x) => key(x) === what ? (on ? '-' : '') + what : x)) } }}><Icon />{name}<span class="switch"><span /></span></button>
      </div>
    }}</Ordered>
    <p class="lab">Labels</p>
    <Seg label="Labels" options={[{ id: 'under', label: 'Under title' }, { id: 'above', label: 'Above title' }, { id: 'hidden', label: 'Hidden' }]} value={b.labelPlace} pick={(labelPlace) => { glide(); updateBoard(id, { labelPlace }) }} />
    <p class="lab">Due soon means</p>
    <Seg label="Due soon means" options={[{ id: '3', label: '3 days' }, { id: '7', label: '1 week' }, { id: '14', label: '2 weeks' }]} value={`${b.dueSoon}`} pick={(n) => updateBoard(id, { dueSoon: +n })} />
    <p class="hint">Cards show their due date only when it is soon, or late.</p>
    <p class="hint">Everyone on this board sees the same.</p>
  </>
}

/** The settings of the view that is open. */
/** From a view to all the cards of its board. */
const Whole = ({ id, b, close }: { id: string; b: ShownBoard['board']; close: () => void }) => <><a class="item" style="margin:-5px 0 0" href={boardPath(id)} onClick={close}><span class="dot" data-c={b.color} /><span class="cut">{b.name}</span></a><hr /></>

function ViewPage({ id, b, v, close, more }: { id: string; b: ShownBoard['board']; v: View; close: () => void; more: () => void }) {
  const [wrong, setWrong] = useState('')
  const rename = (name: string) => { const no = taken(id, name, v.id); setWrong(no); return no ? Promise.resolve(false) : renameView(id, v, name) }
  return <>
    <Whole id={id} b={b} close={close} />
    <label class="l" for="vname">View name</label>
    <div onInput={() => setWrong('')}><Edit id="vname" held={v.id} value={v.name} maxLength={60} autocomplete="off" save={rename} /></div>
    {wrong && <p class="hint bad" role="alert">{wrong}</p>}
    <p class="hint" style="margin:8px 0 10px">Everyone on this board sees the same views.</p>
    <button class="item" onClick={() => { close(); question.value = { title: `Delete the view “${v.name}”?`, text: 'It goes away for everyone on this board. Its cards stay on the board. This can’t be undone.', label: 'Delete view', yes: () => deleteView(id, v) } }}><Bin />Delete this view</button>
    <hr /><button class="item" onClick={more}><Cog /><span class="cut grow">Settings of {b.name}</span><More /></button>
  </>
}

/** What opens under the name of the board in the bar. `soon` gets the window to share it before the click. */
export function BoardPanel({ id, b, admin, close, share, soon }: { id: string; b: ShownBoard['board']; admin: boolean; close: () => void; share: () => void; soon: () => void }) {
  const v = role.value !== 'read' ? openView.value : undefined
  const [page, setPage] = useState<'view' | 'front' | 'labels' | undefined>(v && 'view'), been = useRef<typeof page>(undefined)
  const back = () => { been.current = page; setPage(undefined) }, opener = (x: typeof page) => (el: HTMLElement | null) => { if (been.current === x) focus(el) }
  return (
    <Pop close={close} page={v && page === 'view' ? 0 : page && page !== 'view' ? 2 : 1}>{v && page === 'view' ? <ViewPage id={id} b={b} v={v} close={close} more={() => setPage(undefined)} /> : page === 'front' && admin ? <CardFront id={id} b={b} back={back} /> : page === 'labels' ? <>
      <button class="item" style="margin:-5px 0 7px" ref={focus} onClick={back}><Back />Back</button>
      <p class="lab">Labels</p>
      <BoardLabels id={id} />
    </> : <>
      {!v && openView.value && <Whole id={id} b={b} close={close} />}
      {v && <button class="item" style="margin:-5px 0 7px" ref={page ? undefined : opener(undefined)} onClick={() => setPage('view')}><Back />Back</button>}
      {admin && <><label class="l" for="bname">Board name</label>
      <Edit id="bname" held={id} value={b.name} maxLength={200} save={(name) => updateBoard(id, { name })} />
      <label class="l" for="bcode" style="margin-top:14px">Code<State id={'code:' + id} /></label>
      <Edit id="bcode" held={'code:' + id} class="field caps" value={b.code} maxLength={10} autocomplete="off" autocapitalize="characters" spellcheck={false} aria-describedby="bcodeh" save={(code) => run('PATCH', '/boards/' + id, { code }, 'code:' + id)} />
      <p class="hint" id="bcodeh" style="margin:6px 0 0">Cards are {b.code || 'HOME'}-1, {b.code || 'HOME'}-2, and so on. After a change, old links keep working.</p>
      <p class="lab" style="margin-top:14px">Color</p>
      <div class="sws wide">{boardColors.map((c) => <button key={c} class="sw" data-c={c} style="background:var(--t)" aria-label={c} aria-pressed={b.color === c} onClick={() => updateBoard(id, { color: c })} />)}</div>
      <button class="item" ref={opener('front')} onClick={() => setPage('front')}><Day />What cards show<More /></button></>}
      {role.value !== 'read' && <button class="item" ref={opener('labels')} onClick={() => setPage('labels')}><Tag />Labels<More /></button>}
      <button class="item" onPointerEnter={soon} onClick={share}>{admin ? <><Give />Share</> : <><Group />Who is on this board</>}</button>
      <button class="item" onClick={() => { close(); if (!recent.value) recall() }}><Past />Recent changes</button>
      {admin && <button class="item" onClick={() => { close(); askArchive(id, b.name, () => { history.pushState({ inApp: true }, '', '/'); dispatchEvent(new PopStateEvent('popstate')) }) }}><Box />Archive this board</button>}
    </>}</Pop>
  )
}
