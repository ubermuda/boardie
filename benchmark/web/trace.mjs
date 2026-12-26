// What the page works on while a board opens: its own time per kind of work, up to when the cards show.
//   node web/trace.mjs [--device=phone] [--cards=1000] [--times=10] base other
import { Chrome, median } from './chrome.mjs'
import { start } from './servers.mjs'

const args = process.argv.slice(2), option = (n, or) => args.find((a) => a.startsWith(`--${n}=`))?.split('=')[1] ?? or
const names = args.filter((a) => !a.startsWith('--')), sizes = option('cards', '1000').split(','), times = Number(option('times', 10))
const s = await start(names), c = await Chrome.open(s.cookie, option('device', 'computer')), all = {}
async function trace(url) {
  const events = []
  let over
  const hear = (m) => { if (m.method === 'Tracing.dataCollected') events.push(...m.params.value); if (m.method === 'Tracing.tracingComplete') over() }
  c.told.add(hear)
  await c.send('Tracing.start', { transferMode: 'ReportEvents', traceConfig: { includedCategories: ['devtools.timeline', 'blink.user_timing', 'v8', 'disabled-by-default-v8.gc'] } })
  const at = await c.show(url), origin = await c.run('performance.timeOrigin')
  await new Promise((ok) => { over = ok; c.send('Tracing.end') })
  c.told.delete(hear)
  const made = events.find((e) => e.name === 'made'), { pid, tid } = made, zero = made.ts - at.made * 1000
  const mine = events.filter((e) => e.pid === pid && e.tid === tid && e.ph === 'X' && e.ts >= zero && e.ts < zero + at.done * 1000).sort((a, b) => a.ts - b.ts || b.dur - a.dur)
  const own = {}, open = []
  for (const e of mine) {
    while (open.length && open.at(-1).ts + open.at(-1).dur <= e.ts) open.pop()
    if (open.length) own[open.at(-1).name] -= e.dur / 1000
    own[e.name] = (own[e.name] ?? 0) + e.dur / 1000
    open.push(e)
  }
  return own
}
for (let i = -2; i < times; i++) for (const size of sizes) for (const x of s.all) { const own = await trace(`http://localhost:${x.port}${s.boards[size].path}`); if (i >= 0) (all[`${size} ${x.name}`] ??= []).push(own) }
await c.close(); await s.stop()
const kinds = [...new Set(Object.values(all).flat().flatMap(Object.keys))]
const table = Object.fromEntries(kinds.map((k) => [k, Object.fromEntries(Object.entries(all).map(([n, r]) => [n, +median(r.map((o) => o[k] ?? 0)).toFixed(1)]))]).filter(([, v]) => Math.max(...Object.values(v)) >= 1).sort((a, b) => Object.values(b[1]).at(-1) - Object.values(a[1]).at(-1)))
console.table(table)
process.exit(0)
