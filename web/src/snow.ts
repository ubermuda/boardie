// Snow. Six quick taps on the bird start it, and six more end it. It falls for a while, piles
// up on the lists, and melts in the end. A finger or the mouse wipes a pile away, and
// shaking a phone throws all of them off, while more snow falls.
const step = 3 // px of a list for each height in its pile
const falls = 120, ends = 200 // seconds, and what lies there melts in between

interface Flake { x: number; y: number; r: number; vx: number; vy: number; sway: number; /** Falls in front of the lists, instead of on them. */ front: boolean; /** Seconds left, for what was thrown. */ life?: number }
/** `h` is how high it is, and `now` how high it looks, a moment behind. */
export interface Pile { h: number[]; now: number[] }

/** How much fits: uneven, and less at the ends. */
const room = (i: number, n: number) => (11 + 3 * Math.sin(i / 6)) * Math.min(1, .3 + Math.min(i, n - 1 - i) / 7)

/** Snow lands in one place of a pile that is `n` wide, and rolls down to where it stays. */
export function land({ h }: Pile, i: number, n: number, much: number) {
  const at = (j: number) => h[j] ?? 0
  for (let left = much; left > 0; left--) {
    let j = i
    for (;;) {
      const to = at(j - 1) < at(j + 1) ? j - 1 : j + 1
      if (to < 0 || to >= n || at(to) > at(j) - 1) break
      j = to
    }
    h[j] = Math.min(Math.max(at(j), room(j, n)), at(j) + Math.min(1, left))
  }
}

/** Says true for the second hard push within a second. Putting a phone down is only one. */
export function shaken() {
  let last = -Infinity
  return (force: number, now: number) => {
    if (force < 13 || now - last < 100) return false
    const again = now - last < 1000
    last = now
    return again
  }
}

const some = (from: number, to: number) => from + Math.random() * (to - from)
let stop: (() => void) | null = null

/** `motion` is done once the phone was asked if we may feel it move. After a no it never tells. */
export function snow(motion: Promise<unknown>) {
  if (stop) return stop()
  const canvas = document.createElement('canvas'), c = canvas.getContext('2d')!
  canvas.setAttribute('aria-hidden', 'true')
  // Over the bar and the lists, and under menus. The colors are read back for drawing.
  canvas.style.cssText = 'position:fixed;inset:0;width:100%;height:100%;z-index:25;pointer-events:none;color:light-dark(#fff,#e6ecf6);outline-color:light-dark(#a9bbd899,#8494b099)'
  document.querySelector('.kb')!.append(canvas)

  let flakes: Flake[] = [], time = 0, last = performance.now(), due = 0, over = false
  const piles = new Map<string, Pile>()
  const off = new AbortController(), how = { signal: off.signal, passive: true, capture: true }

  const lists = () => [...document.querySelectorAll<HTMLElement>('[data-list]')].map((el) => ({ id: el.dataset.list!, r: el.getBoundingClientRect() }))

  /** Takes the snow off a list between two places, and throws it. */
  const clear = (id: string, r: DOMRect, from: number, to: number, vx: number) => {
    const p = piles.get(id)
    if (!p) return
    for (let i = Math.max(0, Math.ceil((from - r.left) / step)); i <= (to - r.left) / step && i * step < r.width; i++) {
      for (let up = p.now[i] ?? 0; up > some(0, 5); up -= 5) flakes.push({ x: r.left + i * step, y: r.top - up, r: some(1.2, 3), vx: vx + some(-70, 70), vy: -some(20, 150), sway: 0, front: true, life: some(.5, 1.3) })
      p.h[i] = p.now[i] = 0
    }
  }

  let was: { x: number; y: number; at: number } | null = null
  const wipe = ({ clientX: x, clientY: y }: { clientX: number; clientY: number }, wide: number) => {
    const now = performance.now(), from = was && now - was.at < 100 ? was : { x, y, at: now - 16 }
    was = { x, y, at: now }
    const speed = (x - from.x) / Math.max(8, now - from.at) * 300
    for (const { id, r } of lists()) if (Math.max(y, from.y) > r.top - 14 - wide && Math.min(y, from.y) < r.top + wide / 2) clear(id, r, Math.min(x, from.x) - wide, Math.max(x, from.x) + wide, speed)
  }
  addEventListener('pointermove', (e) => { if (e.pointerType !== 'touch') wipe(e, 12) }, how)
  // A pointer event stops when the finger scrolls. These don't.
  for (const kind of ['touchstart', 'touchmove'] as const) addEventListener(kind, (e) => wipe(e.changedTouches[0]!, 22), how)

  const shake = () => { const to = Math.random() < .5 ? -160 : 160; for (const { id, r } of lists()) clear(id, r, 0, innerWidth, to) }
  stop = () => {
    over = true
    shake()
    for (const f of flakes) if (!f.life) Object.assign(f, { vx: some(-400, 400), vy: some(-250, 250), front: true, life: some(.4, 1.1) })
  }
  const hard = shaken()
  const feel = (e: DeviceMotionEvent) => {
    const a = e.acceleration
    if (a && hard(Math.hypot(a.x!, a.y!, a.z!), performance.now())) shake()
  }
  const listen = () => { if (!off.signal.aborted) addEventListener('devicemotion', feel, how) }
  motion.then(listen, listen)

  const end = () => { off.abort(); canvas.remove(); stop = null }

  const frame = (now: number) => {
    // Another page took its place.
    if (!canvas.isConnected || !document.querySelector('.lists')) return end()
    const t = Math.min(now - last, 50) / 1000, w = canvas.clientWidth, h = canvas.clientHeight, sharp = Math.min(devicePixelRatio, 2)
    last = now
    time += t
    const falling = !over && time < falls
    if (falling) for (due += t * w * .028; due > 1; due--) {
      const r = some(1.1, 2.7)
      flakes.push({ x: some(-20, w + 20), y: -5, r, vx: some(-8, 8), vy: 25 + r * 28, sway: some(0, 6), front: Math.random() < .5 })
    }

    const at = lists()
    flakes = flakes.filter((f) => {
      if (f.life) { f.life -= t; f.vy += 520 * t; if (f.life <= 0) return false }
      f.x += (f.vx + (f.sway && 14 * Math.sin(time * 1.3 + f.sway))) * t
      f.y += f.vy * t
      if (!f.front) for (const { id, r } of at) {
        if (f.x < r.left || f.x >= r.right) continue
        const n = Math.floor(r.width / step), i = Math.min(n - 1, Math.floor((f.x - r.left) / step))
        const p = piles.get(id), top = r.top - (p?.now[i] ?? 0)
        if (f.y < top) continue
        // The list came to it from the side.
        if (f.y > r.top + 12) { f.front = true; break }
        const pile = p ?? { h: [], now: [] }
        piles.set(id, pile)
        land(pile, i, n, f.r * f.r * 2.5)
        return false
      }
      return f.y < h + 5
    })

    // A new size also makes it empty.
    canvas.width = w * sharp
    canvas.height = h * sharp
    c.scale(sharp, sharp)
    const { color, outlineColor } = getComputedStyle(canvas)
    c.fillStyle = color
    c.strokeStyle = outlineColor
    c.beginPath()
    for (const f of flakes) { const r = f.r * Math.min(1, (f.life ?? 1) * 3); c.moveTo(f.x + r, f.y); c.arc(f.x, f.y, r, 0, 7) }
    c.stroke()
    c.fill()

    // An outline would also be there where no snow lies.
    c.shadowColor = outlineColor
    c.shadowBlur = 3 * sharp
    for (const { id, r } of at) {
      const p = piles.get(id)
      if (!p) continue
      const n = Math.floor(r.width / step), high = (i: number) => p.now[i] ?? 0
      for (let i = 0; i < n; i++) {
        if (time > falls) p.h[i] = Math.max(0, (p.h[i] ?? 0) - t / 5)
        p.now[i] = high(i) + ((p.h[i] ?? 0) - high(i)) * Math.min(1, t * 5)
      }
      // It follows the round corners of the list: over the top of the snow, and back under it.
      c.beginPath()
      for (let i = -n; i <= n; i++) {
        const j = Math.abs(i), x = Math.min(j * step, r.width), d = Math.max(0, 12 - Math.min(x, r.width - x))
        c.lineTo(r.left + x, r.top + 12 - Math.sqrt(144 - d * d) - (i > 0 ? (high(j - 1) + 2 * high(j) + high(j + 1)) / 4 : -Math.min(1, high(j))))
      }
      c.fill()
    }

    if (!falling && !flakes.length && (over || time > ends)) return end()
    requestAnimationFrame(frame)
  }
  requestAnimationFrame(frame)
}
