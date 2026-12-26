// What the page works on while it reacts, with 1,000 cards: its own time per kind of work.
//   node web/profile.mjs [--device=phone] [--cards=1000] [--times=8] base other
import { setTimeout as sleep } from 'node:timers/promises'
import { Chrome, median } from './chrome.mjs'
import { call, start } from './servers.mjs'
const args = process.argv.slice(2), option = (n, or) => args.find((a) => a.startsWith(`--${n}=`))?.split('=')[1] ?? or
const names = args.filter((a) => !a.startsWith('--')), size = option('cards', '1000'), times = Number(option('times', 8))
const s = await start(names), c = await Chrome.open(s.cookie, option('device', 'computer')), all = {}, agent = { Authorization: 'Bearer ' + s.agent.key }
const mouse = (type, x, y, more) => c.send('Input.dispatchMouseEvent', { type, x, y, button: 'left', buttons: type === 'mouseReleased' ? 0 : 1, clickCount: 1, ...more })
const place = (list, card) => c.run(`(() => { const e = document.querySelectorAll('[data-list]')[${list}].querySelectorAll('[data-card]')[${card}], r = e.getBoundingClientRect(); return { x: r.x + r.width / 2, y: r.y + r.height / 2, id: e.dataset.card } })()`)
async function trace(name, what, wait) {
  const events = []; let over
  const hear = (m) => { if (m.method === 'Tracing.dataCollected') events.push(...m.params.value); if (m.method === 'Tracing.tracingComplete') over() }
  c.told.add(hear)
  await c.run('bench.quiet = true')
  await c.send('Tracing.start', { transferMode: 'ReportEvents', traceConfig: { includedCategories: ['devtools.timeline', 'blink.user_timing'] } })
  await what(); await sleep(wait)
  await new Promise((ok) => { over = ok; c.send('Tracing.end') })
  c.told.delete(hear)
  const count = {}; for (const e of events) if (e.name === 'FunctionCall' || e.name === 'Layout' || e.name === 'UpdateLayoutTree') count[e.pid + ':' + e.tid] = (count[e.pid + ':' + e.tid] ?? 0) + (e.dur ?? 0)
  const main = Object.entries(count).sort((a, b) => b[1] - a[1])[0]?.[0], mine = events.filter((e) => e.pid + ':' + e.tid === main && e.ph === 'X').sort((a, b) => a.ts - b.ts || b.dur - a.dur)
  const own = {}, open = []
  for (const e of mine) { while (open.length && open.at(-1).ts + open.at(-1).dur <= e.ts) open.pop(); if (open.length) own[open.at(-1).name] -= e.dur / 1000; own[e.name] = (own[e.name] ?? 0) + e.dur / 1000; own['n ' + e.name] = (own['n ' + e.name] ?? 0) + 1; if (e.name === 'UpdateLayoutTree') own['elements styled'] = (own['elements styled'] ?? 0) + (e.args?.elementCount ?? 0); open.push(e) }
  ;(all[name] ??= []).push(own)
}
for (const x of s.all) {
  await c.show(`http://localhost:${x.port}${s.boards[size].path}`); await sleep(1500)
  for (let i = 0; i < times; i++) {
    if (!c.device.mobile) {
      const a = await place(0, 1)
      await mouse('mouseMoved', a.x, a.y, { buttons: 0 }); await sleep(100); await mouse('mousePressed', a.x, a.y); await sleep(50)
      await trace(x.name + ' lift', () => mouse('mouseMoved', a.x + 9, a.y + 3), 60)
      await trace(x.name + ' held 0.5 s', async () => {}, 500)
      await trace(x.name + ' drop', () => mouse('mouseReleased', a.x + 9, a.y + 3), 100)
      await sleep(400)
    }
    const { id } = await place(0, 3)
    await trace(x.name + ' agent change', () => call(x.port, 'PATCH', '/cards/' + id, { title: `Card ${i}` }, agent), 3500)
    await trace(x.name + ' idle 2 s', async () => {}, 2000)
  }
}
await c.close(); await s.stop()
for (const [n, r] of Object.entries(all)) { const kinds = [...new Set(r.flatMap(Object.keys))]; console.log('\n' + n); for (const [k, v] of kinds.map((k) => [k, median(r.map((o) => o[k] ?? 0))]).filter(([k, v]) => !k.startsWith('n ') && v >= .8).sort((a, b) => b[1] - a[1]).slice(0, 9)) console.log('  ', k.padEnd(30), v.toFixed(1), '×' + median(r.map((o) => o['n ' + k] ?? 0))) }
process.exit(0)
