// How long an open board takes to react: dragging, the keyboard, a new card, changes by an agent, and scrolling.
//   node web/use.mjs [--times=20] [--device=phone] [--cards=1000] base base:again other
// "shown" is the time from the event to the frame that shows it. "work" is all the time the page was busy with it.
import { appendFileSync } from 'node:fs'
import { setTimeout as sleep } from 'node:timers/promises'
import { Chrome, median } from './chrome.mjs'
import { call, start } from './servers.mjs'

const args = process.argv.slice(2), option = (n, or) => args.find((a) => a.startsWith(`--${n}=`))?.split('=')[1] ?? or
const names = args.filter((a) => !a.startsWith('--')), sizes = option('cards', '50,1000,5000').split(','), times = Number(option('times', 20)), device = option('device', 'computer')
const s = await start(names), c = await Chrome.open(s.cookie, device), results = {}
const { slow, mobile } = c.device, agent = { Authorization: 'Bearer ' + s.agent.key }

/** What the page did while something happened. */
async function during(what, then = 250, watch = false) {
  await c.run(`bench.after = {}, bench.frames = [], bench.on = true, ${watch ? 'bench.loud()' : 'bench.quiet = true'}, 0`)
  await sleep(50)
  const before = await c.work()
  await what()
  await sleep(then * (slow > 1 ? 2 : 1))
  const after = await c.work(), { frames, ...b } = await c.run('bench.on = false, bench.quiet = true, { frames: bench.frames, ...bench.after }')
  const gaps = frames.slice(1).map((t, i) => t - frames[i])
  return { work: after.task - before.task, longest: Math.max(...gaps), late: gaps.filter((g) => g > 25).length, gaps, ...b }
}
const mouse = (type, x, y, more) => c.send('Input.dispatchMouseEvent', { type, x, y, button: 'left', buttons: type === 'mouseReleased' ? 0 : 1, clickCount: 1, ...more })
const key = async (k, code, modifiers = 0, text) => { for (const type of [text ? 'keyDown' : 'rawKeyDown', 'keyUp']) await c.send('Input.dispatchKeyEvent', { type, key: k, code: k, windowsVirtualKeyCode: code, modifiers, text: type === 'keyUp' ? undefined : text }) }
const place = (list, card) => c.run(`(() => { const e = document.querySelectorAll('[data-list]')[${list}].querySelectorAll('[data-card]')[${card}], r = e.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2, id: e.dataset.card } })()`)

async function round(x, size, i, keep) {
  const b = s.boards[size], add = (what, v) => { if (keep) ((results[size] ??= {})[x.name] ??= {})[what] = [...(results[size][x.name][what] ?? []), v] }
  if (!mobile) {
    // From the first list to the second and back, so that every round starts the same.
    for (const [from, to] of [[0, 1], [1, 0]]) {
      const a = await place(from, 1), z = await place(to, 2)
      await mouse('mouseMoved', a.x, a.y, { buttons: 0 })
      await sleep(80)
      await mouse('mousePressed', a.x, a.y)
      const lift = await during(() => mouse('mouseMoved', a.x + 9, a.y + 3), 100)
      add('lift, shown', lift.pointermove?.[0]); add('lift, work', lift.work)
      const drag = await during(async () => { for (let j = 1; j <= 24; j++) { await mouse('mouseMoved', a.x + (z.x - a.x) * Math.min(1, j / 12), a.y + (z.y - a.y) * Math.min(1, j / 12) + Math.max(0, j - 12) * 18); await sleep(16) } }, 60, true)
      add('drag, work', drag.work); add('drag, longest frame', drag.longest)
      const drop = await during(() => mouse('mouseReleased', z.x, z.y + 216))
      add('drop, shown', drop.pointerup?.[0]); add('drop, work', drop.work)
    }
    await c.run(`document.querySelector('[data-list] [data-card]').focus()`)
    const down = await during(() => key('ArrowDown', 40), 120)
    add('arrow key, shown', down.keydown?.[0])
    const moved = await during(() => key('ArrowDown', 40, 8), 200)
    add('move with keyboard, shown', moved.keydown?.[0]); add('move with keyboard, work', moved.work)
    await sleep(1500) // until "saved" is gone
    await key('ArrowUp', 38, 8)
    await sleep(300)
    await key('n', 78, 0, 'n')
    await sleep(250)
    await c.send('Input.insertText', { text: `New card ${i}` })
    const made = await during(() => key('Enter', 13, 0, '\r'))
    add('new card, shown', made.keydown?.[0]); add('new card, work', made.work)
    await key('Escape', 27)
    await sleep(300)
  }
  // A new card scrolls its list to the end.
  await c.run(`document.querySelectorAll('.cards').forEach((x) => { x.scrollTop = 0 })`)
  await sleep(300)
  const { id } = await place(0, 3)
  const one = await during(() => call(x.port, 'PATCH', '/cards/' + id, { title: `Card changed by an agent, ${i}` }, agent), 3400 / (slow > 1 ? 2 : 1)) // with its highlight, which goes after 3 s
  add('agent changes a card, shown', one.change?.[0]); add('agent changes a card, work', one.work)
  const move = await during(() => call(x.port, 'POST', `/cards/${id}/move`, { listId: b.lists[i % 2 ? 0 : 1], first: true }, agent), 700)
  add('agent moves a card, shown', move.change?.[0]); add('agent moves a card, work', move.work)
  await sleep(300)
  const many = await during(() => Promise.all(b.cards.slice(50 - 20).slice(0, 20).map((card, j) => call(x.port, 'PATCH', '/cards/' + card, { title: `Card in a batch ${i}-${j}` }, agent))), 600, true)
  add('20 changes at once, work', many.work); add('20 changes at once, longest frame', many.longest)
  if (size !== '50') {
    const at = await place(0, 2)
    await c.run(`document.querySelector('[data-list] .cards').scrollTop = 0`)
    const scroll = await during(() => c.send('Input.synthesizeScrollGesture', { x: Math.min(at.x, 200), y: 500, yDistance: -8000, speed: 5000, gestureSourceType: mobile ? 'touch' : 'mouse' }), 50, true)
    add('scroll, work per s', scroll.work / scroll.gaps.reduce((a, g) => a + g, 0) * 1000); add('scroll, longest frame', scroll.longest); add('scroll, late frames in 100', scroll.late / scroll.gaps.length * 100)
    await c.run(`document.querySelector('[data-list] .cards').scrollTop = 0`)
  }
}

/** A version that stopped showing changes would look fast. */
async function check(x, size) {
  await c.run(`document.querySelectorAll('.cards').forEach((x) => { x.scrollTop = 0 })`)
  await sleep(500)
  const b = s.boards[size], { data } = await call(x.port, 'GET', '/boards/' + b.id, undefined, agent)
  const real = b.lists.map((l) => data.cards.filter((k) => k.listId === l && !k.archivedAt).sort((p, q) => p.position < q.position ? -1 : 1).slice(0, 8).map((k) => k.title).join())
  const seen = await c.run(`[...document.querySelectorAll('[data-list]')].map((l) => [...l.querySelectorAll('[data-card]')].slice(0, 8).map((k) => k.dataset.title).join())`)
  if (real.some((r, i) => r !== seen[i])) throw new Error(`${x.name} doesn't show what is on the board`)
}

const each = 4 // rounds per visit
for (const size of sizes) for (let v = 0; v * each < times; v++) for (const x of [...s.all].sort(() => Math.random() - .5)) {
  await c.show(`http://localhost:${x.port}${s.boards[size].path}`)
  await sleep(800)
  for (let i = -1; i < each; i++) await round(x, size, v * 10 + i + 1, i >= 0)
  await check(x, size)
}
await c.close(); await s.stop()
for (const [size, by] of Object.entries(results)) {
  console.log(`\n${size} cards, ${device}, median ms`)
  console.table(Object.fromEntries(Object.keys(Object.values(by)[0]).map((what) => [what, Object.fromEntries(Object.entries(by).map(([n, r]) => [n, +median(r[what]).toFixed(1)]))])))
}
appendFileSync(new URL('../out/web/use.jsonl', import.meta.url), JSON.stringify({ at: new Date().toISOString(), device, times, results }) + '\n')
process.exit(0)
