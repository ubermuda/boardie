// The order of the boards, which each person has for themselves. A board is dragged to another
// place, or moved with Shift and the arrow keys, on the page with all boards and in the menu
// on the bird.
import { Component, createRef, type JSX } from 'preact'
import { useEffect, useRef, useState } from 'preact/hooks'
import { useComputed } from '@preact/signals'
import { arrange, cancel, drag, ghost, makeRoom, over, press, type Move } from './drag'

/** What goes on the element of a board. */
interface At { 'data-board': string; class: string; style: { order?: string } }
interface Thing { id: string; name: string }
/** `move` is for what isn't a board, such as what cards show. */
interface Props<T> { class: string; all: T[]; move?: Move; children: (b: T, at: At) => JSX.Element }

/** While one is held, only styles move them. Without its element, a finger would lose what it holds. */
export function Ordered<T extends Thing>({ class: name, all, move, children }: Props<T>) {
  const box = useRef<HTMLElement | null>(null), [said, say] = useState('')
  const id = useComputed(() => drag.value?.box && drag.value.box === box.current ? drag.value.id : '').value
  const to = useComputed(() => over.value?.index ?? 0).value
  const ids = all.map((b) => b.id), lost = !!id && !ids.includes(id)
  if (id && !lost) { ids.splice(ids.indexOf(id), 1); ids.splice(to, 0, id) }
  useEffect(() => { if (lost) cancel() }, [lost])
  useEffect(() => { const el = box.current; return () => { if (el && drag.peek()?.box === el) cancel() } }, [])
  const key = (e: KeyboardEvent) => { const at = arrange.key?.(e, all, move); if (at) say(at) }
  return <>
    <Places class={name} order={ids.join()} box={box} down={(e) => { if (all.length > 1) press(e, 'board', '', undefined, move) }} keys={key}>
      {all.map((b) => children(b, { 'data-board': b.id, class: b.id === id ? ' void' : '', style: id ? { order: `${ids.indexOf(b.id)}` } : {} }))}
    </Places>
    {/* Comes last, so that the form above the boards has them right under it, to move them along with it. */}
    <p class="said" role="status">{said}</p>
  </>
}

/** Slides them to their places when the order changes, whoever changed it. */
class Places extends Component<{ class: string; order: string; box: { current: HTMLElement | null }; down: (e: PointerEvent) => void; keys: (e: KeyboardEvent) => void }> {
  el = createRef<HTMLDivElement>()
  override componentDidMount() { this.props.box.current = this.el.current }
  override getSnapshotBeforeUpdate(old: { order: string }) {
    const now = this.props.order, box = this.el.current!, on = document.activeElement as HTMLElement
    // A board that came or left isn't another order.
    if (now === old.order || now.length !== old.order.length) return null
    return { slide: makeRoom.in?.(box, drag.peek()), on: box.contains(on) ? on : null }
  }
  override componentDidUpdate(_: unknown, __: unknown, was: { slide: (() => void) | undefined; on: HTMLElement | null } | null) {
    // An element that moves on the page loses the focus.
    if (was?.on && document.activeElement !== was.on) was.on.focus({ preventScroll: true })
    was?.slide?.()
    if (was?.on && !drag.peek()) was.on.scrollIntoView({ block: 'nearest' })
  }
  override render() { return <div class={this.props.class} ref={this.el} onPointerDown={this.props.down} onKeyDown={this.props.keys}>{this.props.children}</div> }
}

/** What is being dragged, under the pointer. */
export function InHand() {
  const d = drag.value, small = useComputed(() => drag.value?.kind === 'card' && (over.value?.index ?? 0) < 0).value
  if (!d) return null
  return <div class={'ghost' + (small ? ' small' : '') + (d.copy ? ' copy' : '')} inert ref={(el) => { ghost.el = el; if (el && d.copy) el.replaceChildren(d.copy) }} style={`width:${d.w}px${d.copy ? `;height:${d.h}px` : ''}`}>{d.copy ? null : d.title}</div>
}
