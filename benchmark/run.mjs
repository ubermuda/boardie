// Measures each app, one at a time, and adds a line per app and run to out/results.jsonl.
//   node run.mjs [--from=1] [--runs=3] [app ...]
import { spawnSync } from 'node:child_process'
import { appendFileSync, existsSync, mkdirSync, readdirSync, readFileSync, writeFileSync } from 'node:fs'
import { Browser, counter } from './browser.mjs'
import { Opener } from './open.mjs'
import { project, sh, sleep, Stack, text, title } from './lib.mjs'

const args = process.argv.slice(2), runs = Number(args.find((a) => a.startsWith('--runs='))?.slice(7) ?? 3)
const from = Number(args.find((a) => a.startsWith('--from='))?.slice(7) ?? 1)
const named = args.filter((a) => !a.startsWith('--'))
const names = named.length ? named : readdirSync('apps').filter((f) => f.endsWith('.yaml')).map((f) => f.slice(0, -5))
const sizes = { small: 50, large: 1000 }
const log = (...a) => console.log(new Date().toISOString().slice(11, 19), ...a)

const volumes = (stack) => Object.values(JSON.parse(stack.compose('config', '--format', 'json')).volumes).map((v) => v.name)
const copy = (from, to) => sh('docker', 'run', '--rm', '-v', `${from}:/from:ro`, '-v', `${to}:/to`, 'debian:bookworm-slim', 'sh', '-c', 'cp -a /from/. /to/')
const kept = (stack, v) => `kept-${project}-${stack.name}-${v}`

/** A new install: containers and volumes, not started yet. */
function install(stack, app) {
  stack.clean()
  stack.compose('create')
  app.volumes?.(volumes(stack).filter((v) => stack.name.endsWith('sqlite') || !v.endsWith('_db')))
}

/** Fills a new install with the two boards once, and keeps a copy that every run starts from. */
async function fill(stack, app) {
  const first = kept(stack, volumes(stack)[0]), file = `out/${stack.name}.boards.json`
  if (existsSync(file) && sh('docker', 'volume', 'ls', '-q').split('\n').includes(first)) return JSON.parse(readFileSync(file, 'utf8'))
  log(stack.name, 'filling')
  install(stack, app)
  await stack.start(app.ready)
  await app.setup()
  const boards = {}
  for (const [size, count] of Object.entries(sizes)) {
    const b = boards[size] = await app.createBoard(size === 'small' ? 'Small' : 'Large')
    b.cards = []
    for (let i = 0; i < count; i++) b.cards.push(await app.addCard(b, i % 5, title(i), text))
  }
  await sleep(3000)
  stack.down()
  for (const v of volumes(stack)) copy(v, kept(stack, v))
  writeFileSync(file, JSON.stringify(boards))
  return boards
}

async function run(name, n) {
  const stack = new Stack(name), app = await import(`./apps/${name.split('-')[0]}.mjs`)
  const boards = await fill(stack, app), out = { name, n, at: new Date().toISOString(), browser: {}, api: {} }

  install(stack, app)
  out.firstStart = await stack.start(app.ready)
  await sleep(30_000)
  out.idle = stack.memory()

  stack.clean()
  stack.compose('create')
  for (const v of volumes(stack)) copy(kept(stack, v), v)
  out.start = await stack.start(app.ready)
  await sleep(3000)

  const browser = await Browser.open(app, boards.small), opener = await Opener.open(app, boards.small, await browser.session())
  for (const [size, b] of Object.entries(boards)) {
    const o = out.browser[size] = { first: [], again: [], move: [], add: [] }
    for (let i = 0; i < 5; i++) o.first.push(await opener.show(b, true))
    for (let i = 0; i < 10; i++) o.again.push(await opener.show(b))
    await browser.show(b)
    await sleep(1000)
    for (let i = 0; i < 20; i++) o.move.push(await browser.move(i % 2, 1 - i % 2))
    for (let i = 0; i < 20; i++) o.add.push(await browser.add(`New card ${n}-${i}`))
  }
  await browser.show(boards.large)
  out.used = stack.memory()
  await opener.close()
  const session = await browser.session()
  await browser.close()

  const bytes = await counter(), second = await Browser.open(app, boards.small, session)
  for (const [size, b] of Object.entries(boards)) {
    bytes.bytes = 0
    await second.show(b, true)
    await sleep(4000)
    out.browser[size].download = bytes.bytes
  }
  await second.close()
  bytes.close()

  // No faster than 8 a second, because Boardie takes 600 a minute from one script by default.
  await app.signIn()
  const timed = async (into, fn) => { const at = performance.now(); await fn(); into.push(performance.now() - at); await sleep(125) }
  for (const [size, b] of Object.entries(boards)) {
    const o = out.api[size] = { move: [], add: [] }
    for (let i = 0; i < 5; i++) await app.moveCard(b, b.cards[i], (i + 1) % 5) // warm up
    for (let i = 5; i < 45; i++) await timed(o.move, () => app.moveCard(b, b.cards[i], (i + 1) % 5))
    for (let i = 0; i < 40; i++) await timed(o.add, () => app.addCard(b, i % 5, `By script ${n}-${i}`, text))
  }
  out.after = stack.memory()
  stack.clean()
  return out
}

mkdirSync('out', { recursive: true })
const one = args.find((a) => a.startsWith('--one='))?.slice(6)
if (one) {
  try {
    const out = await run(one, from)
    appendFileSync('out/results.jsonl', JSON.stringify(out) + '\n')
    log(one, `run ${from}`, `start ${out.start.toFixed()} ms, idle ${out.idle.total.toFixed()} MB, used ${out.used.total.toFixed()} MB, open ${out.browser.large.again.map((v) => v.toFixed()).join(' ')}`)
    process.exit(0)
  } catch (e) {
    log(one, `run ${from} failed`, e.message)
    appendFileSync('out/failures.jsonl', JSON.stringify({ name: one, n: from, error: e.message }) + '\n')
    // Leave the failed stack for inspection. Never retry a failed Docker write.
    process.exit(1)
  }
}
for (let n = from; n <= runs; n++) {
  // Every run starts with another app, so that no app always comes first. Each runs in a
  // process of its own, so that a failed one leaves no browser or port behind.
  for (const [i] of names.entries()) {
    const name = names[(i + n - 1) % names.length]
    if (spawnSync(process.execPath, ['run.mjs', `--one=${name}`, `--from=${n}`], { stdio: 'inherit' }).status !== 0) process.exit(1)
  }
}
