// The middle of the rounds for each measurement.
import { readFileSync } from 'node:fs'
import { out } from './lib.mjs'

const rows = (process.argv[2] ?? out + '/results.jsonl').split(',').flatMap((f) => readFileSync(f, 'utf8').trim().split('\n').map(JSON.parse))
const names = [...new Set(rows.map((r) => r.name))].sort(), whats = [...new Set(rows.map((r) => (r.disk ? 'disk ' : '') + r.what))]
const mid = (a) => { a = a.filter((x) => x !== undefined).sort((x, y) => x - y); return a.length ? (a[(a.length - 1) >> 1] + a[a.length >> 1]) / 2 : NaN }
const show = (x) => (x >= 100 ? x.toFixed(0) : x >= 10 ? x.toFixed(1) : x.toFixed(2)).padStart(10)
console.log(' '.repeat(30) + names.map((n) => n.padStart(10)).join(''))
for (const w of whats) {
  const of = (n, f) => mid(rows.filter((r) => r.name === n && (r.disk ? 'disk ' : '') + r.what === w).map(f))
  for (const [f, label] of [['ms', 'ms'], ['held', 'MB held'], ['all', 'MB all'], ['p50', 'p50 ms'], ['p99', 'p99 ms'], ['cpu', 'cpu ms'], ['rate', '/s'], ['size', 'bytes']]) {
    const get = f === 'rate' ? (r) => r.n && r.what.includes('x16') ? r.n / r.seconds : undefined : (r) => r[f] || undefined
    const v = names.map((n) => of(n, get))
    if (v.some((x) => x === x)) console.log(`${w} ${label}`.padEnd(30) + v.map(show).join(''))
  }
}
