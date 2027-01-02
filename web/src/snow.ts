// Snow, for as long as the button in the bar is on. It falls on every page and piles up on
// the lists of a board and on the tiles of all boards. A finger or the mouse wipes a pile
// away. Turned off, it fades out.
import { snowing } from './seasons'

const shade = '#98abcc99' // around the snow, or it can't be seen on white
const step = 3 // px of a list for each height in its pile

interface Flake { x: number; y: number; r: number; vx: number; vy: number; /** Falls in front of what is higher up than this, instead of on it. */ past: number; /** Seconds left, for what was thrown. */ life?: number }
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

const some = (from: number, to: number) => from + Math.random() * (to - from)

export function snow() {
  // What lies is under everything that can cover a list, and what falls is over the bar too.
  // Like the button, both hide with less motion.
  const [lying, falling] = ['flake lying', 'flake'].map((name) => {
    const canvas = document.createElement('canvas')
    canvas.className = name
    document.querySelector('.kb')!.append(canvas)
    return canvas.getContext('2d')!
  }) as [CanvasRenderingContext2D, CanvasRenderingContext2D]
  const canvas = falling.canvas

  let flakes: Flake[] = [], last = performance.now(), due = 0
  const piles = new Map<string, Pile>()
  const off = new AbortController()

  const lists = () => [...document.querySelectorAll<HTMLElement>('[data-list], .tile')].map((el) => ({ id: el.dataset.list ?? el.querySelector('a')!.getAttribute('href')!, r: el.getBoundingClientRect() }))

  const wide = 18 // px around a finger or the mouse
  let was: { x: number; y: number; at: number } | null = null
  // Pointer events stop when the finger scrolls. Those for a touch don't.
  for (const kind of ['mousemove', 'touchstart', 'touchmove'] as const) addEventListener(kind, (e) => {
    const { clientX: x, clientY: y } = 'touches' in e ? e.changedTouches[0]! : e
    // The snow is behind these.
    if ((e.target as Element).closest?.('.pop, dialog, .news, .toast')) { was = null; return }
    // Everything on the way from the last place, or a quick one would leave snow behind.
    const from = was && e.timeStamp - was.at < 100 ? was : { x, y }
    was = { x, y, at: e.timeStamp }
    for (const { id, r } of lists()) {
      const p = piles.get(id)
      if (!p || Math.max(y, from.y) < r.top - 14 - wide || Math.min(y, from.y) > r.top + wide / 2) continue
      for (let i = 0; i * step < r.width; i++) {
        const at = r.left + i * step
        if (at < Math.min(x, from.x) - wide || at > Math.max(x, from.x) + wide) continue
        for (let up = p.now[i] ?? 0; up > some(0, 5); up -= 5) flakes.push({ x: at, y: r.top - up, r: some(1.2, 3), vx: (x - from.x) * 15 + some(-70, 70), vy: -some(20, 150), past: Infinity, life: some(.5, 1.3) })
        p.h[i] = p.now[i] = 0
      }
    }
  }, { signal: off.signal, capture: true })

  const forget = snowing.subscribe((yes) => {
    if (yes) return
    off.abort()
    for (const { canvas } of [lying, falling]) canvas.animate({ opacity: 0 }, 400).finished.then(() => canvas.remove())
  })

  const frame = (now: number) => {
    if (!canvas.isConnected) {
      forget()
      // Signed out, and not turned off. By now it can be on again.
      if (!off.signal.aborted) snowing.value = false
      return
    }
    const t = Math.min(now - last, 50) / 1000, w = canvas.clientWidth, h = canvas.clientHeight, sharp = Math.min(devicePixelRatio, 2)
    last = now
    // What scrolled under the bar is out of sight, and so is its snow.
    const at = lists(), bar = document.querySelector('.top')?.getBoundingClientRect(), low = !!bar && bar.top > h / 2, from = low ? 0 : bar?.bottom ?? 0, to = low ? bar.top : h
    // Each row gets its part, or the first one would catch it all.
    const rows = [...new Set(at.map(({ r }) => r.top))].filter((y) => y > from && y < to)
    for (due += t * w * .028; due > 1; due--) {
      const r = some(1.1, 2.7)
      flakes.push({ x: some(0, w), y: -5, r, vx: 0, vy: 25 + r * 28, past: Math.random() < .5 ? Infinity : rows[Math.floor(some(0, rows.length))] ?? Infinity })
    }

    flakes = flakes.filter((f) => {
      if (f.life) { f.life -= t; f.vy += 520 * t; if (f.life <= 0) return false }
      f.x += (f.vx + 14 * Math.sin(now / 800 + f.r * 9)) * t
      f.y += f.vy * t
      for (const { id, r } of at) {
        if (r.top < f.past || f.x < r.left || f.x >= r.right) continue
        const n = Math.floor(r.width / step), i = Math.min(n - 1, Math.floor((f.x - r.left) / step))
        const pile = piles.get(id) ?? { h: [], now: [] }
        if (f.y < r.top - (pile.now[i] ?? 0)) continue
        // The list came to it from the side.
        if (f.y > r.top + 12) { f.past = Infinity; break }
        piles.set(id, pile)
        land(pile, i, n, f.r * f.r * 2.5)
        return false
      }
      return f.y < h + 5
    })

    // A new size also makes it empty.
    for (const c of [lying, falling]) {
      c.canvas.width = w * sharp
      c.canvas.height = h * sharp
      c.scale(sharp, sharp)
      c.fillStyle = '#fff'
      c.strokeStyle = c.shadowColor = shade
    }
    let c = falling
    c.beginPath()
    for (const f of flakes) { const r = f.r * Math.min(1, (f.life ?? 1) * 3); c.moveTo(f.x + r, f.y); c.arc(f.x, f.y, r, 0, 7) }
    c.stroke()
    c.fill()

    // An outline would also be there where no snow lies.
    c = lying
    c.beginPath()
    c.rect(0, from, w, to - from)
    c.clip()
    c.shadowBlur = 3 * sharp
    for (const { id, r } of at) {
      const p = piles.get(id)
      if (!p) continue
      const n = Math.floor(r.width / step), high = (i: number) => p.now[i] ?? 0
      for (let i = 0; i < n; i++) p.now[i] = high(i) + ((p.h[i] ?? 0) - high(i)) * t * 5
      // It follows the round corners of the list: over the top of the snow, and back under it.
      c.beginPath()
      for (let i = -n; i <= n; i++) {
        const j = Math.abs(i), x = Math.min(j * step, r.width), d = Math.max(0, 12 - Math.min(x, r.width - x))
        c.lineTo(r.left + x, r.top + 12 - Math.sqrt(144 - d * d) - (i > 0 ? (high(j - 1) + 2 * high(j) + high(j + 1)) / 4 : -Math.min(1, high(j))))
      }
      c.fill()
    }

    requestAnimationFrame(frame)
  }
  requestAnimationFrame(frame)
}
