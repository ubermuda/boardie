import { signal } from '@preact/signals'
import type { ComponentChildren } from 'preact'
import { useState } from 'preact/hooks'
import { ListTree, Rows3 } from 'lucide'
import { Bar } from './bar'
import { numberOf } from './codes'
import { actorsOf, byKind, digest, span, type Fact, type Note, type Sum } from './digest'
import { pastIcon } from './past'
import { earlier, fresh, lines, recall, recent, type Line, type Place } from './recap'
import { codeOf, shownBoard } from './store'
import type { ActorRef } from './types'
import { Act, Auto, By, Down, icon, nameOf, plural, Seg, Wait } from './ui'

const Tree = icon(ListTree), Rows = icon(Rows3)
// Up to this many cards nothing is folded away.
const few = 6

const byCard = signal(localStorage.getItem('recapByCard') === 'y')
const show = (cards: boolean) => { byCard.value = cards; try { localStorage.setItem('recapByCard', cards ? 'y' : '') } catch { /* full, or not allowed */ } }

const capital = (text: string) => text.slice(0, 1).toUpperCase() + text.slice(1)
const Badge = ({ place }: { place: Place }) => <span class="badge" data-lc={place.color}>{place.name}</span>
const Said = ({ fact, first }: { fact: Fact; first?: boolean }) => <>{first ? capital(fact.text) : fact.text}{fact.place && <> <Badge place={fact.place} /></>}</>

/** Lights up what is new since it was last on screen. */
const lit = (...seqs: number[]) => fresh.value && Math.max(...seqs) > fresh.value.after ? ' ' + fresh.value.touch : ''

/** The faces of a few, on top of each other. */
function Stack({ actors, most, small }: { actors: ActorRef[]; most: number; small?: boolean }) {
  const shown = actors.length > most ? actors.slice(0, most - 1) : actors, others = actors.slice(shown.length)
  const one = (a: ActorRef) => <span key={a.agentId ?? a.personId} data-tip={nameOf(a)} {...(!small && { tabIndex: 0, role: 'img', 'aria-label': nameOf(a) })}><By a={a} /></span>
  const names = others.map(nameOf).join(', ')
  return (
    <span class={small ? 'heads mini' : 'heads'} {...(small && { role: 'img', 'aria-label': 'By ' + actors.map(nameOf).join(', ') })}>
      {shown.map(one)}
      {others.length > 0 && <span data-tip={names} {...(!small && { tabIndex: 0, role: 'img', 'aria-label': names })}><span class="face others" aria-hidden="true">+{others.length}</span></span>}
    </span>
  )
}

// An archived card isn't on the board, and then the event knows its code.
const code = (c: Sum) => codeOf(c.id) || c.code
const Number = ({ card }: { card: Sum }) => <span class="cid">{code(card) ? '#' + numberOf(code(card)!) : ''}</span>
/** Opens the card, unless there is none any more. */
function Row({ card, class: c = '', children }: { card: Sum; class?: string; children: ComponentChildren }) {
  const to = code(card)
  c += lit(card.seq)
  return to && !card.gone ? <a class={c} href={'/b/' + to}>{children}</a> : <div class={c}>{children}</div>
}

/** What a button opens, and the button. */
function Part({ like, text, place, on, toggle, seqs, children }: { /** Of the events in it. */ seqs: number[]; like: string; text: string; place?: Place | undefined; on: boolean; toggle: () => void; children: ComponentChildren }) {
  const Icon = pastIcon(like)
  return <>
    <button class={'kind' + (on ? '' : lit(...seqs))} aria-expanded={on} onClick={toggle}><Icon /><span>{text}{place && <> <Badge place={place} /></>}</span><Down /></button>
    {on && <div class="which">{children}</div>}
  </>
}

/** What was done to a list or the board, with the name of the list as on the board. */
function BoardLine({ line }: { line: Line }) {
  const Icon = pastIcon(line.did), place = line.place?.name && line.did.endsWith(line.place.name) ? line.place : undefined
  return <div class={'fact' + lit(line.seq)}><Icon /><span>{capital(place ? line.did.slice(0, -place.name.length).trimEnd() : line.did)}{place && <> <Badge place={place} /></>}</span></div>
}

const like: Record<string, string> = { moved: 'moved ', new: 'added this card', restored: 'restored ', archived: 'archived ', deleted: 'deleted ', comments: 'commented', small: 'renamed this card' }
const boardText = (n: number) => plural(n, 'change') + ' to lists and the board'

// More than this many aren't shown.
const most = 3
/** The start of each comment, or what each edit did. */
function Notes({ notes }: { notes: Note[] }) {
  const shown = notes.slice(0, notes.length > most ? most - 1 : most), more = notes.length - shown.length
  return <>
    {shown.map((n, i) => <span key={i} class="bit">{n.text && capital(n.text) + (n.quote ? ': ' : '')}{n.quote && <q>{n.quote}</q>}</span>)}
    {more > 0 && <span class="bit">{more} more</span>}
  </>
}

/** Together by what happened. Opening one closes the others, unless there are only a few. */
function Kinds({ cards, board, lists, all }: { cards: Sum[]; board: Line[]; lists: string[]; all: boolean }) {
  const [flipped, flip] = useState<string[]>([])
  const part = (id: string) => ({ on: flipped.includes(id) !== all, toggle: () => flip(flipped.includes(id) ? flipped.filter((x) => x !== id) : all ? [...flipped, id] : [id]) })
  return <>
    {byKind(cards, lists).map((g) => (
      <Part key={g.id} seqs={g.cards.map((c) => c.seq)} like={like[g.kind]!} text={g.text} place={g.place} {...part(g.id)}>
        {g.cards.map((c) => <Row key={c.id} card={c}><Number card={c} /><span class="about"><b>{c.title}</b><Notes notes={c.notes} /></span></Row>)}
      </Part>
    ))}
    {board.length > 0 && <Part seqs={board.map((l) => l.seq)} like="changed the board" text={boardText(board.length)} {...part('board')}>{board.map((l) => <BoardLine key={l.did} line={l} />)}</Part>}
  </>
}

const Rest = ({ facts }: { facts: Fact[] }) => <span class="rest">{facts.map((f, i) => <>{i > 0 && ', '}<Said fact={f} first={!i} /></>)}</span>

/** One summary for each card, the latest first. */
function Cards({ cards, board, several, all }: { cards: Sum[]; board: Line[]; several: boolean; all: boolean }) {
  const [open, setOpen] = useState('')
  const title = (c: Sum) => <span class="on"><b>{c.title}</b><span class="far">{several && <Stack actors={c.actors} most={3} small />}<Number card={c} /></span></span>
  const small = all ? [] : cards.filter((c) => c.kinds.includes('small')), part = (id: string) => ({ on: open === id, toggle: () => setOpen(open === id ? '' : id) })
  return <>
    {[...Map.groupBy(cards.filter((c) => !small.includes(c)), (c) => span(c.at))].map(([when, those]) => <>
      <h3 key={when}>{when}</h3>
      {those.map((c) => {
        const [first, ...rest] = c.facts, Icon = pastIcon(first!.like)
        return <Row key={c.id} card={c} class="whole">{title(c)}<span class="fact"><Icon /><span><Said fact={first!} first /></span></span>{rest.length > 0 && <Rest facts={rest} />}</Row>
      })}
    </>)}
    {small.length > 0 && <Part seqs={small.map((c) => c.seq)} like={like.small!} text={plural(small.length, 'card') + ' with small edits'} {...part('small')}>{small.map((c) => <Row key={c.id} card={c} class="tiny">{title(c)}<Rest facts={c.facts} /></Row>)}</Part>}
    {board.length > 0 && <Part seqs={board.map((l) => l.seq)} like="changed the board" text={boardText(board.length)} {...part('board')}>{board.map((l) => <BoardLine key={l.did} line={l} />)}</Part>}
  </>
}

function Changes({ lines, several, lists }: { lines: Line[]; several: boolean; lists: string[] }) {
  const { cards, board } = digest(lines)
  // More can come in while it is open, and that shouldn't close anything.
  const [all] = useState(cards.length <= few), same = { cards, board, all }
  return byCard.value ? <Cards {...same} several={several} /> : <Kinds {...same} lists={lists} />
}

/** The changes, by what happened or by card. */
export function RecapList({ board }: { board: string }) {
  const lists = shownBoard(board).value?.lists ?? []
  // A card shows the list as it is now. What was done to a list keeps the name from then.
  const placed = (l: Line): Line => {
    const is = lists.find((x) => x.id === l.place?.id), name = (l.card ? is?.name : l.place?.name) || l.place?.name || is?.name
    return { ...l, place: name ? { id: l.place!.id, name, color: is?.color ?? 'none' } : undefined }
  }
  const now = lines.value.map(placed), was = earlier.value.map(placed), past = recent.value
  const actors = actorsOf([...now, ...was]), several = actors.length > 1, both = { several, lists: lists.map((l) => l.id) }
  return (
    <div class="away">
      {actors.length > 0 && <div class="by">
        <Stack actors={actors} most={6} /><span class="names">{several ? actors.length + ' authors' : actors[0] && nameOf(actors[0])}</span>{actors.length === 1 && actors[0]!.automated && <Auto />}
        <Seg label="Show the changes" value={byCard.value ? 'card' : 'kind'} pick={(id) => show(id === 'card')} options={[{ id: 'kind', label: 'By what happened', icon: Tree }, { id: 'card', label: 'By card', icon: Rows }]} />
      </div>}
      <div class="told"><div key={byCard.value ? 'cards' : 'kinds'}>
        {now.length > 0 && <Changes lines={now} {...both} />}
        {now.length > 0 && was.length > 0 && <div class="stop">You stopped reading here</div>}
        {was.length > 0 && <Changes key={past?.from} lines={was} {...both} />}
        {past && (!past.from ? <Wait /> : past.more ? <Act class="link" quiet act={recall}>Show older</Act> : !actors.length && <div class="stop">Nobody else changed anything here in the last 7 days</div>)}
      </div></div>
      <Bar />
    </div>
  )
}
