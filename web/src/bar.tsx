// The scrollbar of a list. The browser's own takes room when it always shows,
// so with a mouse this handle lies on top instead, only under the pointer. It
// never does the scrolling: the wheel, the keys and a finger work as always.
import { useEffect, useRef } from 'preact/hooks'

const inset = 4, least = 32

/** Goes beside what scrolls, in a parent that has a position. */
export function Bar() {
  const ref = useRef<HTMLDivElement>(null), grip = useRef<number | null>(null), place = useRef(() => {})

  useEffect(() => {
    const bar = ref.current!, around = bar.parentElement!, box = around.querySelector(':scope > :is(.cards, .told, .some)')!
    place.current = () => {
      if (grip.current === null && !around.matches(':hover')) return
      const { room, more, size } = measure(box)
      bar.hidden = more < 2
      bar.style.height = size + 'px'
      bar.style.translate = `0 ${(box as HTMLElement).offsetTop + inset + room * box.scrollTop / Math.max(1, more)}px`
    }
    const now = () => place.current(), sizes = new ResizeObserver(now)
    sizes.observe(box); sizes.observe(around)
    box.addEventListener('scroll', now, { passive: true })
    around.addEventListener('pointerenter', now)
    return () => { sizes.disconnect(); box.removeEventListener('scroll', now); around.removeEventListener('pointerenter', now) }
  }, [])
  useEffect(() => place.current()) // what is in it changed

  const box = () => ref.current!.parentElement!.querySelector(':scope > :is(.cards, .told, .some)')!
  const down = (e: PointerEvent) => {
    if (e.button) return
    e.preventDefault()
    ref.current!.setPointerCapture(e.pointerId)
    grip.current = e.clientY - ref.current!.getBoundingClientRect().top
  }
  const move = (e: PointerEvent) => {
    if (grip.current === null) return
    // From where the pointer is each time, because cards that were never on
    // screen only have a guessed height, and the whole changes on the way.
    const b = box(), { room, more } = measure(b)
    b.scrollTop = (e.clientY - grip.current - b.getBoundingClientRect().top - inset) / Math.max(1, room) * more
  }
  const up = () => { grip.current = null }
  // The wheel goes to what is under the pointer, and this isn't in what scrolls.
  const wheel = (e: WheelEvent) => { if (!e.ctrlKey) box().scrollTop += e.deltaY * (e.deltaMode ? 40 : 1) }
  return <div class="thumb" aria-hidden="true" hidden ref={ref} onPointerDown={down} onPointerMove={move} onLostPointerCapture={up} onWheel={wheel} />
}

function measure(box: Element) {
  const high = box.clientHeight - 2 * inset, size = Math.min(high, Math.max(least, high * box.clientHeight / box.scrollHeight))
  return { size, room: high - size, more: box.scrollHeight - box.clientHeight }
}
