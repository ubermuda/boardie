// Turns out/results.jsonl into the tables and graphs of docs/benchmarks.md.
import { readFileSync } from 'node:fs'
import { graph } from './graphs.mjs'
import { images } from './images.mjs'

const all = readFileSync('out/results.jsonl', 'utf8').trim().split('\n').map((l) => JSON.parse(l))
const labels = { boardie: 'Boardie, PostgreSQL', 'boardie-sqlite': 'Boardie, SQLite', planka: 'Planka, PostgreSQL', wekan: 'WeKan, FerretDB', 'kanboard-sqlite': 'Kanboard, SQLite', 'kanboard-postgres': 'Kanboard, PostgreSQL', 'vikunja-sqlite': 'Vikunja, SQLite', 'vikunja-postgres': 'Vikunja, PostgreSQL', kaneo: 'Kaneo, PostgreSQL', kanbn: 'Kan.bn, PostgreSQL', taiga: 'Taiga, PostgreSQL', deck: 'Nextcloud Deck, MariaDB', openproject: 'OpenProject, PostgreSQL' }
const names = Object.keys(labels).filter((n) => all.some((r) => r.name === n))
const at = (list, p) => { const s = [...list].sort((a, b) => a - b); return s[Math.min(s.length - 1, Math.ceil(p * s.length) - 1)] }
const mid = (list) => at(list, 0.5)
const ms = (n) => n >= 9950 ? `${(n / 1000).toFixed(0)} s` : n >= 995 ? `${(n / 1000).toFixed(1)} s` : `${n.toFixed()} ms`
const both = (list) => `${ms(mid(list))} (${ms(at(list, 0.95))})`
const table = (title, columns, cell) => {
  console.log(`\n${title}\n\n| | ${columns.map((c) => c[0]).join(' | ')} |\n| --- |${' ---: |'.repeat(columns.length)}`)
  for (const n of names) { const runs = all.filter((r) => r.name === n); console.log(`| ${labels[n]} | ${columns.map((c) => cell(runs, c, n)).join(' | ')} |`) }
}
const plain = (runs, c, n) => c[1](runs, n)
const mb = (n) => `${n < 10 ? n.toFixed(1) : Math.round(n).toLocaleString('en-US')} MB`
const kb = (n) => n > 995e3 ? `${(n / 1e6).toFixed(1)} MB` : `${(n / 1e3).toFixed()} KB`
const size = images(names)

table('Memory', [
  ['New install', (r) => mb(mid(r.map((x) => x.idle.total)))],
  ['App', (r) => mb(mid(r.map((x) => x.idle.app)))],
  ['Database', (r) => r[0].idle.db ? mb(mid(r.map((x) => x.idle.db))) : 'in the app'],
  ['In use', (r) => mb(mid(r.map((x) => x.used.total)))],
  ['`docker stats`, new install', (r) => mb(mid(r.map((x) => x.idle.docker)))],
  ['`docker stats`, in use', (r) => mb(mid(r.map((x) => x.used.docker)))],
], plain)
table('Install and start', [
  ['Images', (_, n) => mb(size[n].total)],
  ['First start', (r) => ms(mid(r.map((x) => x.firstStart)))],
  ['Start with data', (r) => ms(mid(r.map((x) => x.start)))],
  ['First visit, 50 cards', (r) => kb(mid(r.map((x) => x.browser.small.download)))],
  ['First visit, 1,000 cards', (r) => kb(mid(r.map((x) => x.browser.large.download)))],
], plain)
const flat = (get) => (runs, [, key]) => both(runs.flatMap((r) => get(r, key)))
const [open, change, api] = [
  [['First visit, 50 cards', ['small', 'first']], ['Again, 50 cards', ['small', 'again']], ['First visit, 1,000 cards', ['large', 'first']], ['Again, 1,000 cards', ['large', 'again']]],
  [['Add, 50 cards', ['small', 'add', 'shown']], ['Add, 1,000 cards', ['large', 'add', 'shown']], ['Move, 50 cards', ['small', 'move', 'saved']], ['Move, 1,000 cards', ['large', 'move', 'saved']]],
  [['Add, 50 cards', ['small', 'add']], ['Move, 50 cards', ['small', 'move']], ['Add, 1,000 cards', ['large', 'add']], ['Move, 1,000 cards', ['large', 'move']]],
]
table('Opening a board', open, flat((r, [s, k]) => r.browser[s][k]))
table('Changing a board in the browser', change, flat((r, [s, k, v]) => r.browser[s][k].map((x) => x[v])))
table('API', api, flat((r, [s, k]) => r.api[s][k]))
const bars = (title, get, text) => ({ title, rows: names.map((name) => { const value = get(all.filter((r) => r.name === name)); return { name, label: labels[name], value, text: text(value) } }) })
const timed = (title, get) => bars(title, (runs) => mid(runs.flatMap(get)), ms)
graph('memory', [bars('Memory of a new install', (runs) => mid(runs.map((r) => r.idle.total)), mb)])
graph('download', [bars('Download of a first visit, 50 cards', (runs) => mid(runs.map((r) => r.browser.small.download)), kb)])
graph('open', [timed('Open a board again, 50 cards', (r) => r.browser.small.again), timed('Open a board again, 1,000 cards', (r) => r.browser.large.again)])
graph('change', [timed('Add a card, 1,000 cards', (r) => r.browser.large.add.map((x) => x.shown)), timed('Move a card, 1,000 cards', (r) => r.browser.large.move.map((x) => x.saved))])
graph('api', [timed('Add a card, 1,000 cards', (r) => r.api.large.add), timed('Move a card, 1,000 cards', (r) => r.api.large.move)])
console.log('\nRuns:', names.map((n) => `${n} ${all.filter((r) => r.name === n).length}`).join(', '))
