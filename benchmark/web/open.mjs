// How long a board takes to open, step by step, for versions of Boardie next to each other.
//   node web/open.mjs [--times=200] [--after=1500] [--device=computer|phone] [--cards=50,1000,5000] base base:again other
// Versions are programs in out/web/bin. The order is random. `base:again` is a control: the
// difference between it and `base` is noise.
import { appendFileSync } from 'node:fs'
import { Chrome, median } from './chrome.mjs'
import { start } from './servers.mjs'

const args = process.argv.slice(2), option = (n, or) => args.find((a) => a.startsWith(`--${n}=`))?.split('=')[1] ?? or
const times = Number(option('times', 200)), device = option('device', 'computer'), cards = option('cards', '50,1000,5000').split(',')
const after = Number(option('after', 0)) // ms to wait for cards that come later
const names = args.filter((a) => !a.startsWith('--')), s = await start(names)
const c = await Chrome.open(s.cookie, device), results = {}
const todo = []
for (let i = -3; i < times; i++) { // the first three only fill caches
  const round = names.flatMap((name) => cards.map((size) => ({ name, size, i })))
  for (let j = round.length - 1; j > 0; j--) { const k = Math.floor(Math.random() * (j + 1)); [round[j], round[k]] = [round[k], round[j]] }
  todo.push(...round)
}
for (const { name, size, i } of todo) {
  const at = await c.show(`http://localhost:${s.all.find((x) => x.name === name).port}${s.boards[size].path}`, after), w = await c.work()
  await new Promise((ok) => setTimeout(ok, 120)) // for what the app still does in the background
  if (i >= 0) ((results[size] ??= {})[name] ??= []).push({
    answer: at.answered, receive: at.received - at.answered, start: at.read - at.received, read: at.known - at.read, make: at.made - at.known, draw: at.done - at.made, done: at.done,
    ...(after ? { filled: at.filled, longest: at.longest } : {}),
    style: w.style, layout: w.layout, nodes: w.nodes, heap: w.heap,
  })
}
await c.close(); await s.stop()
for (const [size, by] of Object.entries(results)) {
  console.log(`\n${size} cards, ${device}, ${times} times, median ms`)
  console.table(Object.fromEntries(Object.entries(by).map(([n, all]) => [n, { ...Object.fromEntries(Object.keys(all[0]).map((k) => [k, +median(all.map((x) => x[k])).toFixed(1)])), p95: +median(all.map((x) => x.done), .95).toFixed(1) }])))
}
appendFileSync(new URL('../out/web/open.jsonl', import.meta.url), JSON.stringify({ at: new Date().toISOString(), device, times, results }) + '\n')
process.exit(0)
