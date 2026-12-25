// The scrollbar of what scrolls in the app. The browser's own takes room when it always shows,
// so with a mouse this handle lies on top instead, only under the pointer. It
// never does the scrolling: the wheel, the keys and a finger work as always.
import type { ComponentChildren } from 'preact'
import { useEffect, useRef } from 'preact/hooks'

const inset = 4, least = 32

const beside = (bar: Element) => bar.parentElement!.querySelector<HTMLElement>(':scope > :is(.cards, .told, .some, .body, .page, .lists)')!

/** A page that scrolls. */
export const Page = ({ children }: { children: ComponentChildren }) => <div class="held"><main class="page">{children}</main><Bar /></div>

/** Goes beside what scrolls, in a parent that has a position. `flat` is for what scrolls sideways. */
export function Bar({ flat = false }: { flat?: boolean }) {
  const ref = useRef<HTMLDivElement>(null), grip = useRef<number | null>(null), place = useRef(() => {}), sizes = useRef<ResizeObserver | null>(null)

  useEffect(() => {
    const bar = ref.current!, around = bar.parentElement!, box = beside(bar)
    place.current = () => {
      if (grip.current === null && !around.matches(':hover')) return
      const { room, more, size } = measure(box, flat)
      const at = inset + room * (flat ? box.scrollLeft : box.scrollTop) / Math.max(1, more) + 'px'
      bar.hidden = more < 2
      bar.style[flat ? 'width' : 'height'] = size + 'px'
      bar.style.translate = flat ? at : `0 calc(${box.offsetTop}px + ${at})`
    }
    const now = () => place.current(), all = sizes.current = new ResizeObserver(now)
    all.observe(box); all.observe(around)
    box.addEventListener('scroll', now, { passive: true })
    around.addEventListener('pointerenter', now)
    return () => { all.disconnect(); box.removeEventListener('scroll', now); around.removeEventListener('pointerenter', now) }
  }, [])
  useEffect(() => {
    place.current() // what is in it changed
    // A page or a card is one part, which can also grow on its own.
    const box = beside(ref.current!)
    if (box.matches('.body, .page') && box.firstElementChild) sizes.current!.observe(box.firstElementChild)
  })

  const from = (e: PointerEvent, el: Element) => { const r = el.getBoundingClientRect(); return flat ? e.clientX - r.left : e.clientY - r.top }
  const down = (e: PointerEvent) => {
    if (e.button) return
    e.preventDefault()
    ref.current!.setPointerCapture(e.pointerId)
    grip.current = from(e, ref.current!)
  }
  const move = (e: PointerEvent) => {
    if (grip.current === null) return
    // From where the pointer is each time, because cards that were never on
    // screen only have a guessed height, and the whole changes on the way.
    const b = beside(ref.current!), { room, more } = measure(b, flat)
    b[flat ? 'scrollLeft' : 'scrollTop'] = (from(e, b) - grip.current - inset) / Math.max(1, room) * more
  }
  const up = () => { grip.current = null }
  // The wheel goes to what is under the pointer, and this isn't in what scrolls.
  const wheel = (e: WheelEvent) => {
    if (e.ctrlKey) return
    const b = beside(ref.current!), by = e.deltaMode ? 40 : 1
    b.scrollTop += e.deltaY * by
    b.scrollLeft += e.deltaX * by
  }
  return <div class={'thumb' + (flat ? ' flat' : '')} aria-hidden="true" hidden ref={ref} onPointerDown={down} onPointerMove={move} onLostPointerCapture={up} onWheel={wheel} />
}

function measure(box: Element, flat: boolean) {
  const shown = flat ? box.clientWidth : box.clientHeight, all = flat ? box.scrollWidth : box.scrollHeight
  const long = shown - 2 * inset, size = Math.min(long, Math.max(least, long * shown / all))
  return { size, room: long - size, more: all - shown }
}
