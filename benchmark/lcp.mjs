// From benchmark/: node lcp.mjs, or node lcp.mjs --report out/lcp-.../visits.jsonl
import { randomUUID } from 'node:crypto'
import { appendFileSync, mkdirSync, readFileSync } from 'node:fs'
import { Browser } from './browser.mjs'
import { copy, populate, sleep, Stack } from './lib.mjs'
import { Opener } from './open.mjs'
import * as app from './apps/boardie.mjs'

const names = ['boardie-sqlite', 'boardie']

// Runs in Chrome before the app's scripts. A later candidate can replace the first.
function observe() {
  window.paints = []
  new PerformanceObserver((list) => {
    for (const entry of list.getEntries()) {
      const el = entry.element
      window.paints.push({ ms: entry.startTime, size: entry.size, tag: el?.tagName,
        cls: el?.className, card: !!el?.closest('[data-card]') })
    }
  }).observe({ type: 'largest-contentful-paint', buffered: true })
}

function snapshot() {
  return JSON.stringify({ path: location.pathname, visible: document.visibilityState,
    count: document.querySelectorAll('[data-card]').length, paints: window.paints, observed: performance.now() })
}

function lcp(visit) {
  const ms = visit.paints?.at(-1)?.ms
  if (!Number.isFinite(ms) || ms <= 0 || visit.visible !== 'visible' || visit.count !== 1000) {
    throw new Error('Missing LCP or incomplete board: ' + JSON.stringify(visit))
  }
  return ms
}

async function measure(stack, boards, round, file) {
  await stack.start(app.ready)
  await sleep(3000)
  const browser = await Browser.open(app, boards.small)
  let opener
  try {
    opener = await Opener.open(app, boards.small, await browser.session())
    const chrome = (await opener.send('Browser.getVersion')).product
    await opener.send('Page.addScriptToEvaluateOnNewDocument', { source: `(${observe})()` })
    for (let i = 0; i < 15; i++) {
      const cold = i < 5
      await opener.show(boards.large, cold)
      await sleep(Math.max(0, 3000 - await opener.run('performance.now()')))
      const data = JSON.parse(await opener.run(`(${snapshot})()`))
      if (data.path !== boards.large.path) throw new Error('Unexpected page: ' + data.path)
      lcp(data)
      appendFileSync(file, JSON.stringify({ round, name: stack.name, chrome, cold, i, ...data }) + '\n')
    }
  } finally {
    await opener?.close()
    await browser.close()
  }
}

const volumes = (stack) => JSON.parse(stack.compose('config', '--format', 'json')).volumes

async function run() {
  const id = 'lcp-' + randomUUID(), file = `out/${id}/visits.jsonl`
  mkdirSync(`out/${id}`, { recursive: true })
  console.log(file)
  const seeds = new Map()
  for (let round = 1; round <= 3; round++) {
    for (const name of round === 2 ? [...names].reverse() : names) {
      console.log('Round', round, name)
      if (!seeds.has(name)) {
        const seed = new Stack(name, `${id}-${name}`)
        await seed.start(app.ready)
        const boards = await populate(app)
        await sleep(3000)
        seed.down()
        seeds.set(name, { seed, boards })
      }
      const { seed, boards } = seeds.get(name)
      const stack = new Stack(name, id)
      stack.compose('create')
      const source = volumes(seed)
      for (const [key, volume] of Object.entries(volumes(stack))) copy(source[key].name, volume.name)
      await measure(stack, boards, round, file)
      stack.clean()
      if (round === 3) seed.clean()
    }
  }
  return file
}

function report(file) {
  const visits = readFileSync(file, 'utf8').trim().split('\n').map((line) => JSON.parse(line))
  const rows = []
  for (const name of names) {
    for (const cold of [true, false]) {
      const group = visits.filter((v) => v.name === name && v.cold === cold)
      for (const round of [1, 2, 3]) {
        const indices = new Set(group.filter((v) => v.round === round).map((v) => v.i))
        for (let i = cold ? 0 : 5; i < (cold ? 5 : 15); i++) {
          if (!indices.has(i)) throw new Error(`Missing ${name} round ${round} visit ${i}`)
        }
      }
      const times = group.map(lcp).sort((a, b) => a - b)
      const mid = Math.floor(times.length / 2)
      const median = times.length % 2 ? times[mid] : (times[mid - 1] + times[mid]) / 2
      rows.push([name === 'boardie' ? 'PostgreSQL 18' : 'SQLite', cold ? 'Empty' : 'Warm',
        times.length, median, times[Math.ceil(times.length * 0.95) - 1], times.at(-1)])
    }
  }
  if (visits.length !== 90) throw new Error('Expected 90 visits')
  console.log('| Database | Cache | Visits | Median | 95th percentile | Maximum |')
  console.log('| --- | --- | ---: | ---: | ---: | ---: |')
  for (const [db, cache, n, median, p95, max] of rows) {
    console.log(`| ${db} | ${cache} | ${n} | ${median} ms | ${p95} ms | ${max} ms |`)
  }
}

if (process.argv.length === 2) report(await run())
else if (process.argv[2] === '--report' && process.argv.length === 4) report(process.argv[3])
else throw new Error('Usage: node lcp.mjs [--report file]')
