import { Archive, ChevronRight, Pencil, Trash } from 'lucide'
import { signal } from '@preact/signals'
import type { ComponentChildren } from 'preact'
import { useEffect, useLayoutEffect, useRef, useState } from 'preact/hooks'
import {
  archiveCard, attach, createChecklist, createComment, createItem, deleteAttachment, deleteChecklist, deleteComment, deleteItem, describeCard,
  moveCard, renameCard, renameChecklist, restoreDescription, stopUpload, updateComment, updateItem,
} from './actions'
import { get } from './api'
import { Bar } from './bar'
import { Calendar } from './calendar'
import { boxOf, Menu } from './cardmenu'
import { Choose } from './choose'
import { keep, keepDescription, kept, keptDescription, settle } from './drafts'
import { written } from './due'
import { keyOf } from './filters'
import { isShortcut, numbered, watchNumbers } from './keyboard'
import { Labels } from './label'
import { LinkIcon, Links } from './links'
import { Markdown } from './markdown'
import { assignees, Copy, copyLink } from './menus'
import { Checklist, Clock, pastIcon } from './past'
import { back, view, viewing } from './router'
import { canEdit, loadCard, loadHistory, mine, openPath, problem, role, run, session, signs, shownBoard, shownCard, states, type ShownBoard, type ShownCard, until, writing, wrote } from './store'
import { toast } from './toast'
import type { ActorRef, Attachment, Card, Comment, HistoryEntry, Item } from './types'
import { Viewer } from './viewer'
import { Neighbors } from './walk'
import { Act, Auto, Busy, By, Clip, Close, Day, Dialog, Dots, Due, Edit, focus, Holder, icon, plural, Plus, question, size, Speech, State, Text, Time, useDraft, nameOf, list, useLeave, Wait, who, whose, Join } from './ui'

/** Opened from the Home Screen of an iPhone. Other browsers don't have this. */
const inApp = !!(navigator as { standalone?: boolean }).standalone
/** What the server lets a browser show. */
const isPicture = (a: Attachment) => /^image\/(jpeg|png|gif|webp)$/.test(a.type)
const Box = icon(Archive), Pen = icon(Pencil), Bin = icon(Trash), Side = icon(ChevronRight, 16, 2)
// Whether the sidebar is only icons, remembered in this browser.
const strip = signal(localStorage.getItem('stripCard') === 'y')
const sure = (title: string, text: string, label: string, yes: () => void) => { question.value = { title, text, label, yes } }

export function CardDialog({ id, board }: { id: string; board: string }) {
  const b = shownBoard(board).value, d = shownCard(id).value
  const [missing, setMissing] = useState(false), [history, setHistory] = useState(false)
  // The history starts at its top, and the card comes back where it was.
  const body = useRef<HTMLDivElement>(null), top = useRef(0)
  const show = (on: boolean) => { if (on && !history) top.current = body.current!.scrollTop; setHistory(on) }
  const comment = useRef(false), write = () => { comment.current = false; body.current?.querySelector<HTMLElement>('.addc textarea')?.focus() }
  useLayoutEffect(() => { body.current?.scrollTo(0, history ? 0 : top.current); if (comment.current) write() }, [history])
  // The buttons always show, so what they are about can be out of sight.
  const see = (what: string) => {
    const s = [...body.current!.querySelectorAll(what)].at(-1)?.closest('section'), at = s?.getBoundingClientRect(), box = body.current!.getBoundingClientRect()
    if (at && (at.top < box.top || at.bottom > box.bottom)) s!.scrollIntoView({ behavior: matchMedia('(prefers-reduced-motion: reduce)').matches ? 'auto' : 'smooth' })
  }
  const added = useRef(''), parts = (d?.checklists.length ?? 0) + (d?.attachments.length ?? 0)
  useEffect(() => { if (added.current) see(added.current); added.current = '' }, [parts])
  const [linking, setLinking] = useState(false), [asked, ask] = useState(0), link = (on: boolean) => { setLinking(on); if (on) ask((n) => n + 1) }
  useEffect(() => { if (asked) { body.current!.querySelector<HTMLElement>('.links input')?.focus({ preventScroll: true }); see('.links') } }, [asked])
  useEffect(() => { until(() => loadCard(id)).then((ok) => setMissing(!ok)) }, [id])
  let front = d?.card
  if (!front && b) for (const cards of b.cards.values()) front ??= cards.find((c) => c.id === id)
  const close = () => back(openPath(board))
  const writes = !!d && !d.card.archivedAt && role.value !== 'read'
  useEffect(() => {
    if (!writes) return
    const key = (e: KeyboardEvent) => {
      if (!isShortcut(e, 'c', 1)) return
      e.preventDefault()
      if (history) { comment.current = true; show(false) } else write()
    }
    addEventListener('keydown', key)
    return () => removeEventListener('keydown', key)
  }, [writes, history])
  const [numbers, setNumbers] = useState(false)
  useEffect(() => watchNumbers(setNumbers), [])
  const file = d?.attachments.find((a) => a.id === viewing.value)
  // Removed meanwhile by an agent, or on another device.
  useEffect(() => { if (d && viewing.value && !file) window.history.back() }, [d, file])
  if (!front) return missing ? <Dialog label="Card" width={420} close={close}><h2>This card doesn’t exist</h2><p>It may have been deleted.</p><div class="acts"><button class="btn sec" onClick={close}>Close</button></div></Dialog> : null
  const c = front, archived = !!c.archivedAt, reads = role.value === 'read', noList = !archived && !!b && !b.lists.some((l) => l.id === c.listId)
  const restore = async () => { const ok = await run('POST', `/cards/${id}/restore`); if (ok) toast(`${c.title} is back`, 'back'); return ok }
  const add = (files: Iterable<File>) => { if (!d || archived || reads) return; show(false); added.current = '.ft'; for (const f of files) attach(id, f, session.value.maxUploadMb) }
  return <>
    <Dialog label={c.title} width={820} close={close} padded={false} tall drop={add} dropText={d && !archived && !reads ? 'Drop to attach' : ''}>
      <div class="ct">
        <div class="tt"><div class="ref"><span class="cid">{c.code}</span>{c.code && <button class="ico" aria-label="Copy link" data-tip="Copy link" onClick={() => copyLink(id)}><Copy /></button>}</div><Edit class="field title" multiline aria-label="Card title" maxLength={500} held={id} value={c.title} readOnly={archived || reads} save={(t: string) => renameCard(id, t)} /></div>
        <span class="slot"><State id={'title:' + id} /></span>
        <Neighbors id={id} board={board} />
        <button class="ico big" aria-label="Close" onClick={close}><Close /></button>
      </div>
      {b && <Given c={c} b={b} fixed={archived || reads || noList} />}
      {archived && <div class="note"><span class="grow">This card is archived.</span>{!reads && <Act class="btn sm" act={restore}>Restore</Act>}</div>}
      {noList && <div class="note"><span class="grow">This card’s list is archived. {!reads && ' Restore the list to change the card.'}</span>{!reads && <Act class="btn sm" act={() => run('POST', `/lists/${c.listId}/restore`)}>Restore list</Act>}</div>}
      <div class={'two' + (strip.value ? ' strip' : '')}>
        <div class={'does' + (numbers ? ' numbers' : '')} data-tips={strip.value ? 'left' : undefined}>
          {!reads && <div class="tools" inert={archived}>
            {b && !noList && <Choose label="List" keys={numbered(1)} value={c.listId} options={b.lists.map((l) => ({ id: l.id, name: l.name, dot: l.color }))} pick={(to) => moveCard(board, id, to, -1)} mark={<State id={'list:' + id} />} />}
            <button class="btn sec" {...numbered(2)} data-tip="Add a link" onClick={() => { show(false); link(true) }}><LinkIcon /><span>Add a link</span></button>
            <button class="btn sec" {...numbered(3)} data-tip="Add checklist" onClick={() => { show(false); added.current = '.kh'; createChecklist(id) }}><Checklist /><span>Add checklist</span></button>
            <label class="btn sec file" {...numbered(4)} data-tip="Attach a file"><Clip /><span>Attach a file</span><input type="file" multiple onClick={() => { if (!history) see('.files') }} onChange={(e) => { add([...e.currentTarget.files ?? []]); e.currentTarget.value = '' }} /></label>
          </div>}
          <button class="btn sec" {...numbered(5)} data-tip="History" aria-pressed={history} onClick={() => show(!history)}><Clock /><span>History</span></button>
          {!archived && !reads && <button class="btn sec" {...numbered(6)} data-tip="Archive card" onClick={() => {
            question.value = { title: 'Archive this card?', text: 'It leaves the board. You can bring it back from the archive.', label: 'Archive', safe: true, yes: () => { close(); archiveCard(board, id) } }
          }}><Box /><span>Archive card</span></button>}
          <button class="btn sec fit" {...numbered(7)} data-tip={strip.value ? 'Expand' : 'Collapse'} aria-label={strip.value ? 'Expand the sidebar' : 'Collapse the sidebar'} onClick={() => { strip.value = !strip.value; localStorage.setItem('stripCard', strip.value ? 'y' : '') }}><Side /><span>Collapse</span></button>
        </div>
        {/* It has the focus at first, so that the keys scroll it. */}
        <div class="body" ref={body} tabIndex={-1} data-met>
          {/* The card stays there behind its history, so unsaved text is kept. */}
          <div class="parts" inert={archived} style={history ? 'display:none' : ''}>{d ? <Details d={d} fixed={archived || reads} reads={reads} linking={linking} link={link} /> : <Wait />}</div>
          {history && d && <History d={d} archived={archived || reads} back={() => show(false)} />}
        </div>
        <Bar />
      </div>
      <CommentMenu />
    </Dialog>
    {file && <Viewer key={file.id} a={file} picture={isPicture(file)} inApp={inApp} close={() => window.history.back()} />}
  </>
}

/** The line under the title: who has the card, when it is due, and its labels. There is nobody to choose for somebody on their own. */
function Given({ c, b, fixed }: { c: Card; b: ShownBoard; fixed: boolean }) {
  const a = c.assignee, options = fixed ? null : assignees(c, b.people), done = b.lists.some((l) => l.id === c.listId && l.done)
  const say = a ? <><Holder id={c.id} a={a} named /><span class="cut">Assigned to <b>{mine(a) ? 'you' : nameOf(a)}</b></span></> : <><Join />Assign to someone</>
  const due = c.due && <Due day={c.due} done={done} />, day = c.due ? 'Due ' + written(c.due, { weekday: 'long', month: 'long', day: 'numeric', year: 'numeric' }) : ''
  if (fixed && !a && !due && !c.labels) return null
  return <div class="give">
    {options ? <Choose plain label="Assignee" value={keyOf(a)} say={say} mark={<State id={'who:' + c.id} />} pick={(id) => options.find((o) => o.id === id)!.pick()} options={options} /> : a && <div class="has">{say}</div>}
    {fixed ? due && <span data-tip={day}>{due}</span> : <Choose plain label="Due date" value="" options={[{ id: '', name: day || 'None' }]} say={due || <><Day />Add a due date</>} mark={<State id={'due:' + c.id} />} pick={() => {}} panel={(close) => <Calendar c={c} close={close} />} />}
    <Labels c={c} b={b} fixed={fixed} />
  </div>
}

/** Archived, everything is still in its place, and can't be used. Who can only read sees no buttons that they can't use. */
function Details({ d, fixed, reads, linking, link }: { d: ShownCard; fixed: boolean; reads: boolean; linking: boolean; link: (on: boolean) => void }) {
  const id = d.card.id
  return (
    <>
      <DescriptionPart id={id} text={d.description} fixed={fixed} reads={reads} />
      <Links card={id} all={d.links} open={linking} show={link} fixed={fixed} />
      {d.checklists.map(({ checklist: k, items }) => {
        const n = items.filter((i) => i.done).length, hiding = hidden.value.includes(k.id)
        return (
          <section key={k.id}>
            <div class="kh"><Checklist size={16} /><Edit class="field bare" aria-label="Checklist name" maxLength={200} held={k.id} readOnly={reads} value={k.name} save={(v: string) => renameChecklist(k.id, v)} /><State id={k.id} /><span class="hint">{n} of {items.length}</span>{(n > 0 || hiding) && <button class="btn sm sec" onClick={() => hide(k.id, !hiding)}>{hiding ? 'Show completed' : 'Hide completed'}</button>}{!reads && <button class="btn sm sec" onClick={() => sure(`Remove “${k.name}”?`, items.length ? `Its ${plural(items.length, 'item')} ${items.length === 1 ? 'goes' : 'go'} too. This can’t be undone.` : 'This can’t be undone.', 'Remove', () => deleteChecklist(id, k.id))}>Remove</button>}</div>
            <div class="bar" role="progressbar" aria-label={k.name} aria-valuemin={0} aria-valuemax={items.length} aria-valuenow={n}><div style={`width:${items.length ? n / items.length * 100 : 0}%`} /></div>
            {hiding && n > 0 && n === items.length && <p class="hint">All items are completed and hidden.</p>}
            {items.map((i) => <ItemLine key={i.id} card={id} i={i} off={hiding && i.done} />)}
            {!reads && <AddItem id={k.id} add={(t) => createItem(id, k.id, t)} />}
          </section>
        )
      })}
      {d.attachments.length > 0 && <section><h3 class="sect"><Clip size={16} />Attachments</h3><div class="files">{d.attachments.map((a) => <FileTile key={a.id} card={id} a={a} />)}</div></section>}
      <Comments id={id} all={d.comments} />
    </>
  )
}

function History({ d, archived, back }: { d: ShownCard; archived: boolean; back: () => void }) {
  const id = d.card.id
  return (
    <section class="past">
      <div class="head slim"><h3 class="sect"><Clock size={16} />History<State id={'description:' + id} /></h3><button class="btn sm sec" onClick={back}>Back to the card</button></div>
      {d.history.map((h) => <HistoryLine key={h.id} card={id} h={h} fixed={archived} />)}
      {d.moreHistory && <Act class="link" quiet act={() => loadHistory(id).catch(() => { problem.value = 'The older history couldn’t be loaded. Try again.' })}>Show older</Act>}
    </section>
  )
}

// Which checklists hide their completed items, remembered in this browser.
const hidden = signal<string[]>(JSON.parse(localStorage.getItem('hideDone') ?? '[]'))
const hide = (id: string, on: boolean) => {
  hidden.value = on ? [...hidden.value, id] : hidden.value.filter((x) => x !== id)
  localStorage.setItem('hideDone', JSON.stringify(hidden.value))
}

function Leave({ close, untouched, onKeyDown, children }: { close: () => void; untouched: () => boolean; onKeyDown: (e: KeyboardEvent) => void; children: ComponentChildren }) {
  return <div ref={useLeave<HTMLDivElement>(close, untouched)} onKeyDown={onKeyDown}>{children}</div>
}

/** Who else is busy on the card: with its description, or with an answer. */
const busy = (id: string, description: boolean) => signs.value.filter((s) => s.cardId === id && s.on !== 'card' && (s.on === 'description') === description)

function DescriptionPart({ id, text, fixed, reads }: { id: string; text: string; fixed: boolean; reads: boolean }) {
  const [draft, show] = useState<string | null>(null), [old, setOld] = useState(false)
  const others = busy(id, true).map((s) => <span key={keyOf(s.who)} class="to hint"><By a={s.who} /><span class="cut">{nameOf(s.who)} is editing</span><Busy /></span>)
  const from = useRef(''), down = useRef([0, 0] as [number, number])
  const setDraft = (v: string | null) => { show(v); keepDescription(id, v, from.current) }
  const edit = () => { from.current = text; setOld(false); setDraft(text) }
  // An archived card shows what is saved, and the rest once it is restored.
  useLayoutEffect(() => {
    const was = !fixed && draft === null && states.peek().get('description:' + id) !== 'saving' && keptDescription(id, text)
    if (was) { from.current = was[1]; setOld(true); show(was[0]) }
  }, [fixed])
  const cancel = () => { wrote(id, 'description'); setDraft(null) }
  useEffect(() => () => wrote(id, 'description'), [id])
  const save = () => {
    const v = draft!
    if (v === text) return cancel()
    if (!canEdit()) return
    wrote(id, 'description', true)
    show(null)
    // What was written comes back when it can't be saved.
    settle(id, describeCard(id, v), () => setDraft(v))
  }
  if (reads && draft === null) return text || others.length ? <section><div class="head slim"><h3 class="sect"><Text size={16} />Description</h3>{others}</div>{text && <div class="desc still read"><Markdown text={text} /></div>}</section> : null
  return (
    <section>
      <div class="head slim"><h3 class="sect"><Text size={16} />Description<State id={'description:' + id} /></h3>{others}{draft === null && <button class="btn sm sec unseen" onClick={edit}>Edit description</button>}</div>
      {draft === null ? (
        // The button above is the same thing for the keyboard and screen readers.
        <div class={'desc read' + (text ? '' : ' none')} onPointerDown={(e) => { down.current = [e.clientX, e.clientY] }}
          onClick={(e) => {
            // A drag selects text, and a link opens.
            const [x, y] = down.current
            if (!e.shiftKey && Math.hypot(e.clientX - x, e.clientY - y) < 5 && !(e.target as Element).closest('a')) edit()
          }}>
          {text ? <Markdown text={text} /> : 'Add a description'}
        </div>
      ) : (
        <Leave close={cancel} untouched={() => draft === from.current} onKeyDown={(e: KeyboardEvent) => {
          if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) { e.preventDefault(); save() }
          // Escape would close the card and lose what was written.
          if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); if (draft === from.current) cancel() }
        }}>
          <textarea class="field long" aria-label="Description" rows={7} data-kept ref={old ? undefined : focus} value={draft} onInput={(e) => { setDraft(e.currentTarget.value); writing(id, 'description') }} />
          <p class="hint" style="margin:6px 0 10px">Markdown works: **bold**, `code`, # headings and - lists.</p>
          {old && <p class="hint" style="margin-bottom:10px">You wrote this earlier, and it isn’t saved yet.</p>}
          {text !== from.current && <p class="warn">The description changed while you were writing. Saving replaces it, and the other version stays in the history.</p>}
          {/* Above the preview, which can be long. */}
          <div class="acts"><button class="btn sm" onClick={save}>Save</button><button class="btn sm sec" onClick={cancel}>Cancel</button>{others.length > 0 && <span class="hint">{list(busy(id, true).map((s) => nameOf(s.who)))} {others.length > 1 ? 'are' : 'is'} editing this too. Whoever saves last replaces the other version, which stays in the history.</span>}</div>
          {draft.trim() && <div class="preview" style="margin-top:14px"><p class="hint strong">Preview</p><Markdown text={draft} /></div>}
        </Leave>
      )}
    </section>
  )
}

/** Slides a line open or closed when `off` changes. */
function useFold(off: boolean) {
  const line = useRef<HTMLDivElement>(null), was = useRef(off)
  useLayoutEffect(() => {
    const el = line.current!
    if (was.current === off || matchMedia('(prefers-reduced-motion: reduce)').matches) { was.current = off; return }
    was.current = off
    el.style.height = 'auto'
    const h = el.offsetHeight + 'px'
    el.style.height = ''
    el.animate({ height: off ? [h, '0px'] : ['0px', h], visibility: ['visible', 'visible'], overflow: ['clip', 'clip'] }, { duration: 180, easing: 'ease-out' })
  }, [off])
  return line
}

function ItemLine({ card, i, off }: { card: string; i: Item; off: boolean }) {
  const reads = role.value === 'read'
  const line = useFold(off)
  const [editing, setEditing] = useState(false)
  const at = useRef(1e4), byKey = useRef(false), text = useRef<HTMLButtonElement>(null)
  const start = (el: HTMLElement | null) => { if (el && !el.dataset.met) { focus(el); (el as HTMLTextAreaElement).setSelectionRange(at.current, at.current) } }
  const edit = (e: MouseEvent) => {
    if (!canEdit()) return
    // The cursor goes where the click was, or to the end for the keyboard.
    const spot = e.detail ? document.caretPositionFromPoint?.(e.clientX, e.clientY) : null
    at.current = spot?.offsetNode.nodeType === Node.TEXT_NODE ? spot.offset : 1e4
    byKey.current = false
    setEditing(true)
  }
  useEffect(() => { if (!editing && byKey.current) text.current?.focus() }, [editing])
  return (
    <div class={'it' + (off ? ' off' : '')} ref={line}>
      <label class="tick"><input class="check" type="checkbox" aria-label={i.text} checked={i.done} disabled={reads} onChange={() => updateItem(card, i.id, { done: !i.done })} /></label>
      {editing
        ? <div key="box" class="grow" onKeyDownCapture={(e) => { byKey.current = e.key === 'Enter' || e.key === 'Escape' }}><Edit aria-label="Checklist item" multiline maxLength={1000} take={start} held={i.id} again={() => setEditing(true)} value={i.text} save={(t) => updateItem(card, i.id, { text: t })} done={() => setEditing(false)} /></div>
        : reads ? <span class={'itx' + (i.done ? ' done' : '')}>{i.text}</span> : <button key="text" class={'itx' + (i.done ? ' done' : '')} ref={text} aria-label={`Edit ${i.text}`} onClick={edit}>{i.text}</button>}
      <span class="slot"><State id={i.id} /></span>
      {!reads && <button key="remove" class="ico" aria-label={`Remove ${i.text}`} data-tip="Remove" onClick={() => sure('Remove this item?', `“${i.text}” will be gone. This can’t be undone.`, 'Remove', () => deleteItem(card, i.id))}><Close size={12} /></button>}
    </div>
  )
}

function AddItem({ id, add }: { id: string; add: (t: string) => Promise<boolean> }) {
  const [open, setOpen] = useState(false)
  return open ? <NewItem id={id} add={add} close={() => setOpen(false)} /> : <button class="btn sm sec addi" onClick={() => setOpen(true)}><Plus />{kept('n' + id) ? 'Continue your item' : 'Add an item'}</button>
}

function NewItem({ id, add, close }: { id: string; add: (t: string) => Promise<boolean>; close: () => void }) {
  const [text, set] = useDraft('n' + id)
  const form = useLeave<HTMLFormElement>(close), box = useRef<HTMLInputElement | null>(null)
  return (
    <form class="newi" ref={form} onKeyDown={(e) => { if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); close() } }} onSubmit={(e) => {
      e.preventDefault()
      box.current?.focus()
      const t = text.trim()
      if (!t || !canEdit()) return
      set('')
      add(t).then((ok) => { if (!ok && !kept('n' + id)) set(t) })
    }}>
      <input class="field" aria-label="New checklist item" placeholder="What needs doing?" maxLength={1000} data-kept ref={(el) => { box.current = el; focus(el) }} value={text} onInput={(e) => set(e.currentTarget.value)} />
      <div class="acts"><button class="btn sm" type="submit">Add</button><button class="btn sm sec" type="button" onClick={() => { set(''); close() }}>Cancel</button></div>
    </form>
  )
}

function Comments({ id, all }: { id: string; all: Comment[] }) {
  const [text, show] = useState(() => { const t = kept('c' + id); return all.some((m) => mine(m.author) && m.text === t.trim()) ? '' : t }), [open, setOpen] = useState(!!text)
  const set = (t: string) => { show(t); keep('c' + id, t) }
  const reads = role.value === 'read' && !text
  const form = useLeave<HTMLFormElement>(() => setOpen(false), undefined, !reads)
  const [seen, setSeen] = useState(true), sent = useRef(0)
  // The box is under the comments. While it is used, and while it closes after sending, it stays in view when it or what is above it grows.
  useEffect(() => {
    const el = form.current
    if (!el) return
    let near = false
    const view = new IntersectionObserver((all) => { near = all.at(-1)!.isIntersecting; setSeen(near) })
    const size = new ResizeObserver(() => { if (near && (el.contains(document.activeElement) || Date.now() - sent.current < 600)) el.scrollIntoView({ block: 'nearest' }) })
    // The focus brings it into view, and Safari only tells the observer after the box has grown.
    const used = () => { near = true }
    el.addEventListener('focusin', used)
    view.observe(el)
    size.observe(el.parentElement!)
    return () => { el.removeEventListener('focusin', used); view.disconnect(); size.disconnect() }
  }, [reads])
  const write = () => form.current!.querySelector('textarea')!.focus()
  useEffect(() => () => wrote(id, 'comment'), [id])
  const shut = () => {
    wrote(id, 'comment')
    setOpen(false)
    // The keys scroll the card again.
    form.current!.closest<HTMLElement>('.body')!.focus({ preventScroll: true })
  }
  const post = (e: Event) => {
    e.preventDefault()
    const t = text.trim()
    if (!t || !canEdit()) return
    wrote(id, 'comment', true)
    show('')
    shut()
    sent.current = Date.now()
    settle('c' + id, createComment(id, t), () => { set(t); setOpen(true) })
  }
  const others = busy(id, false)
  if (reads && !all.length && !others.length) return null
  return (
    <section>
      <div class="head slim"><h3 class="sect"><Speech size={16} />Comments</h3>{!seen && !reads && <button class="btn sm sec" onClick={write}>Write a comment</button>}</div>
      {all.map((m) => <CommentLine key={m.id} card={id} m={m} />)}
      {others.map(({ who: a, on }) => <article key={keyOf(a)} class="cm now"><By a={a} /><div><div class="cmh"><strong>{who(a)}</strong><Whose a={a} />{a.automated && <Auto />}<span class="hint">{on === 'comment' ? 'is writing' : 'is thinking'}</span></div><div class="say"><Busy /></div></div></article>)}
      {!reads && <form class={'addc' + (open ? ' open' : '')} ref={form} onSubmit={post} onKeyDown={(e) => { if (e.key === 'Escape' && !e.isComposing) { e.preventDefault(); e.stopPropagation(); shut() } }}>
        <textarea class="field" aria-label="Write a comment" data-kept placeholder="Write a comment" rows={open ? 3 : 1} value={text} onFocus={() => setOpen(true)} onInput={(e) => { set(e.currentTarget.value); if (e.currentTarget.value.trim()) writing(id, 'comment'); else wrote(id, 'comment') }}
          onKeyDown={(e) => { if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) post(e) }} />
        {/* Always there, so that they stay right under the box while it opens and closes. */}
        <div class="post"><div class="acts"><button class="btn sm" type="submit">Post</button><button class="btn sm sec" type="button" onClick={() => { set(''); shut() }}>Cancel</button></div></div>
      </form>}
    </section>
  )
}

// With a finger a comment has a menu instead of its buttons. Some phones say that they can hover.
const touch = matchMedia('(hover: none), (pointer: coarse)').matches
const commentMenu = signal<{ id: string; button: HTMLElement; keys: boolean; edit?: (() => void) | undefined; remove: () => void } | null>(null)

/** Outside of what scrolls, which would cut it off and fade it. */
function CommentMenu() {
  const m = commentMenu.value
  if (!m) return null
  const r = boxOf(m.button)
  const close = () => { commentMenu.value = null; m.button.focus({ preventScroll: true }) }
  return (
    <div class="veil" onClick={(e) => { if (e.target === e.currentTarget) close() }}>
      <Menu under={r} x={r.right - 190} label="Options for this comment" take={m.keys || 'menu'} close={close}>
        {m.edit && <button class="item" role="menuitem" onClick={() => { close(); m.edit!() }}><Pen />Edit</button>}
        <button class="item" role="menuitem" onClick={() => { close(); m.remove() }}><Bin />Delete</button>
      </Menu>
    </div>
  )
}

const Whose = ({ a }: { a: ActorRef }) => whose(a) ? <span class="for">{whose(a)}</span> : null

function CommentLine({ card, m }: { card: string; m: Comment }) {
  const [draft, show] = useState(() => { const t = kept(m.id); return t && t !== m.text ? t : null }), old = useRef(draft !== null)
  const set = (v: string | null) => { show(v); keep(m.id, v === m.text ? '' : v ?? '') }
  const save = () => {
    const t = draft!.trim()
    if (!t || !canEdit()) return
    if (t === m.text) return set(null)
    show(null)
    settle(m.id, updateComment(m.id, t), () => set(t))
  }
  // Of their own, and what their agents wrote. An admin of the board can also delete the others.
  const own = role.value !== 'read' && m.author.personId === session.value.person?.id
  const edit = own ? () => { old.current = false; set(m.text) } : undefined
  const remove = () => sure('Delete this comment?', 'This can’t be undone.', 'Delete', () => deleteComment(card, m.id))
  // Somebody else can delete the comment while its menu is open.
  useEffect(() => () => { if (commentMenu.peek()?.id === m.id) commentMenu.value = null }, [])
  return (
    <article class="cm">
      <By a={m.author} />
      <div>
        <div class="cmh"><strong>{who(m.author)}</strong><Whose a={m.author} />{m.author.automated && <Auto />}<Time at={m.createdAt} />{m.editedAt && <span class="hint">Edited</span>}<State id={m.id} /></div>
        {draft === null
          ? <><div class="say read"><Markdown text={m.text} /></div>{own || role.value === 'admin' ? touch
            ? <button class="ico cma" aria-label="Options for this comment" aria-haspopup="menu" aria-expanded={commentMenu.value?.id === m.id} onClick={(e) => { commentMenu.value = { id: m.id, button: e.currentTarget, keys: !e.detail, edit, remove } }}><Dots /></button>
            : <div class="cma">{edit && <button aria-label="Edit comment" onClick={edit}>Edit</button>}<button aria-label="Delete comment" onClick={remove}>Delete</button></div> : null}</>
          : <><textarea class="field" aria-label="Edit comment" data-kept ref={old.current ? undefined : focus} rows={3} value={draft} onInput={(e) => { set(e.currentTarget.value); e.currentTarget.scrollIntoView({ block: 'nearest' }) }} onKeyDown={(e) => { if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) save(); if (e.key === 'Escape') { e.preventDefault(); e.stopPropagation(); if (draft === m.text) set(null) } }} />
            <div class="acts" style="margin-top:8px"><button class="btn sm" onClick={save}>Save</button><button class="btn sm sec" onClick={() => set(null)}>Cancel</button></div></>}
      </div>
    </article>
  )
}

function HistoryLine({ card, h, fixed }: { card: string; h: HistoryEntry; fixed: boolean }) {
  const [text, set] = useState<string | null>(null)
  const show = async () => {
    if (text !== null) return set(null)
    try { set((await get<{ text: string }>(`/history/${h.id}/description`)).text) } catch { problem.value = 'The earlier version couldn’t be loaded. Try again.' }
  }
  const Icon = pastIcon(h.text)
  return (
    <div class="hl"><span class="hi"><Icon /></span><div><strong>{who(h.actor)}</strong> <Whose a={h.actor} /> {h.actor.automated && <><Auto /> </>}{h.text} <Time at={h.at} />
      {h.hasPrevious && <> <Act class="link" quiet aria-expanded={text !== null} act={show}>{text === null ? 'See earlier version' : 'Hide earlier version'}</Act></>}
      {text !== null && <div class="preview"><p class="pre">{text || 'It was empty.'}</p>{!fixed && <button class="btn sm sec" onClick={() => { restoreDescription(card, h.id, text); set(null) }}>Restore this version</button>}</div>}
    </div></div>
  )
}

function FileTile({ card, a }: { card: string; a: Attachment }) {
  const sending = 'uploading' in a, shows = inApp || isPicture(a)
  const picture = <>{a.hasPreview ? <img src={`/api/v1/attachments/${a.id}/preview`} alt="" loading="lazy" /> : <span class="ext">{(a.name.includes('.') ? a.name.split('.').pop()! : 'file').toUpperCase().slice(0, 5)}</span>}</>
  return (
    <div class="ft">
      {sending ? <div class="pic">{picture}</div> : <a class="pic" data-plain href={`/api/v1/attachments/${a.id}/file`} {...shows ? { onClick: (e: MouseEvent) => { if (e.metaKey || e.ctrlKey || e.shiftKey) return; e.preventDefault(); view(a.id) } } : { download: a.name }} aria-label={`${shows ? 'Open' : 'Download'} ${a.name}`}>{picture}</a>}
      <div class="fd"><p data-tip={a.name}>{a.name}</p><div><span class="hint">{sending ? 'Uploading…' : size(a.size)}<State id={a.id} /></span>{sending ? <button class="link" aria-label={`Cancel uploading ${a.name}`} onClick={() => stopUpload(a.id)}>Cancel</button> : role.value !== 'read' && <button class="link" aria-label={`Remove ${a.name}`} onClick={() => sure('Remove this file?', `${a.name} will be deleted. This can’t be undone.`, 'Remove', () => deleteAttachment(card, a.id))}>Remove</button>}</div></div>
    </div>
  )
}
