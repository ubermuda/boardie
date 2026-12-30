// What every part of the benchmark shares.
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { setTimeout as sleep } from 'node:timers/promises'

export { sleep }
export const arch = process.arch === 'x64' ? 'amd64' : process.arch
export const project = process.env.BENCH_PROJECT ?? 'boardie-benchmark'
export const base = 'http://localhost:8099'
export const user = { email: 'sam@example.com', name: 'sam', password: 'correct horse battery' }
export const lists = ['Ideas', 'Next', 'Doing', 'Review', 'Done']
export const title = (n) => `Card ${String(n).padStart(4, '0')} with a title of a normal length`
export const text = 'Two short sentences that say what has to happen before this card is finished. They are about as long as what people write on a card that needs a little more than its title.'

export const sh = (cmd, ...args) => execFileSync(cmd, args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] })

export const copy = (from, to) => sh('docker', 'run', '--rm', '-v', `${from}:/from:ro`, '-v', `${to}:/to`, 'debian:bookworm-slim', 'sh', '-c', 'cp -a /from/. /to/')

export async function populate(app) {
  const sizes = { small: 50, large: 1000 }
  await app.setup()
  const boards = {}
  for (const [size, count] of Object.entries(sizes)) {
    const b = boards[size] = await app.createBoard(size === 'small' ? 'Small' : 'Large')
    b.cards = []
    for (let i = 0; i < count; i++) b.cards.push(await app.addCard(b, i % 5, title(i), text))
  }
  return boards
}

/** One JSON request. Waits and tries again when an app limits how many it takes. */
export async function send(method, path, body, headers = {}) {
  for (;;) {
    const res = await fetch(base + path, { method, headers: { 'Content-Type': 'application/json', ...headers }, body: body === undefined ? undefined : JSON.stringify(body) })
    const raw = await res.text()
    if (res.status === 429) { await sleep(2000); continue }
    let data = raw
    try { data = JSON.parse(raw) } catch {}
    if (!res.ok) throw Object.assign(new Error(`${method} ${path}: ${res.status} ${raw.slice(0, 300)}`), { data })
    return { data, etag: res.headers.get('etag'), cookie: res.headers.getSetCookie().map((c) => c.split(';')[0]).join('; ') }
  }
}

// Docker Desktop keeps /proc inside its VM. Read only the target container's
// PID namespace, excluding the reader itself. A missing measurement is an error.
function memoryMB(id, retries = 2) {
  if (process.platform === 'darwin') {
    try {
      const pss = sh('docker', 'run', '--rm', '--network=none', '--read-only',
        '--pid=container:' + id, '--cap-add=SYS_PTRACE', 'busybox:latest', 'sh', '-c',
        `exec awk -v self="/proc/$$/smaps_rollup" 'FILENAME != self && $1 == "Pss:" { sum += $2 } END { print sum + 0 }' /proc/[0-9]*/smaps_rollup`)
      if (!(Number(pss) > 0)) throw new Error('Missing PSS for ' + id)
      return Number(pss) / 1024
    } catch (error) {
      // A worker can exit between listing /proc and reading its memory.
      if (retries && /awk: \/proc\/\d+\/smaps_rollup: No such (process|file or directory)/.test(error.stderr)) {
        return memoryMB(id, retries - 1)
      }
      throw error
    }
  }
  let total = 0
  for (const pid of sh('docker', 'top', id, '-eo', 'pid').trim().split('\n').slice(1)) {
    const rollup = readFileSync(`/proc/${pid.trim()}/smaps_rollup`, 'utf8')
    total += Number(/^Pss:\s+(\d+)/m.exec(rollup)?.[1])
  }
  if (!(total > 0)) throw new Error('Missing PSS for ' + id)
  return total / 1024
}

export class Stack {
  constructor(name, projectName = project) { this.name = name; this.project = projectName }
  compose(...args) { return sh('docker', 'compose', '-p', this.project, '-f', `apps/${this.name}.yaml`, '--project-directory', '.', ...args) }
  services() { return this.compose('config', '--services').trim().split('\n') }
  clean() { this.compose('down', '-v', '-t', '30') }
  down() { this.compose('down', '-t', '30') }

  /** Starts what the app needs (database, cache, queues), then the app. Gives back how many ms the app took to answer. */
  async start(ready) {
    this.compose('create')
    // Compose can fall back to emulation even when the host is ARM.
    const images = new Set(this.compose('config', '--images').trim().split('\n'))
    for (const image of images) {
      const platform = sh('docker', 'image', 'inspect', '--format', '{{.Os}}/{{.Architecture}}', image).trim()
      if (platform !== 'linux/' + arch) throw new Error(`${image} is ${platform}, expected linux/${arch}`)
    }
    const all = this.services(), needs = all.filter((s) => /^(db|cache|queue)/.test(s)), own = all.filter((s) => !needs.includes(s) && s !== 'migrate').sort((a, b) => (a === 'app') - (b === 'app')) // a gateway needs to find what is behind it
    if (needs.length) {
      this.compose('start', ...needs)
      const image = JSON.parse(this.compose('config', '--format', 'json')).services
      for (const s of needs) {
        const test = /mariadb/.test(image[s].image) ? 'mariadb-admin ping -h 127.0.0.1 -unextcloud -pnextcloud' : /rabbit/.test(image[s].image) ? 'rabbitmq-diagnostics -q check_port_connectivity'
          : this.name === 'wekan' ? "bash -c '</dev/tcp/127.0.0.1/27017'" : s === 'db' ? 'pg_isready -h localhost' : 'true'
        const deadline = Date.now() + 120_000
        for (let good = 0; good < 3;) {
          if (Date.now() > deadline) throw new Error(`${s} didn't start`)
          try { this.compose('exec', '-T', s, 'sh', '-c', test); good++ } catch (error) {
            if (/read-only file system|input\/output error|no space left|failed to write/i.test(error.message)) throw error
            good = 0
          }
          await sleep(300)
        }
      }
      await sleep(2000)
    }
    const id = (s) => this.compose('ps', '-aq', s).trim()
    const migrate = all.includes('migrate') && id('migrate'), ids = own.map(id)
    const at = performance.now()
    if (migrate) sh('docker', 'start', '-a', migrate)
    sh('docker', 'start', ...ids)
    for (;;) {
      try { if ((await fetch(base + ready, { signal: AbortSignal.timeout(5000) })).ok) return performance.now() - at } catch {}
      if (performance.now() - at > 600_000) throw new Error(`${this.name} didn't start\n${this.compose('logs', '--tail', '40')}`)
      await sleep(10)
    }
  }

  /** Memory in MB of all processes of the app and its database, shared memory counted once. */
  memory() {
    const out = { app: 0, db: 0, docker: 0 }
    for (const service of this.services()) {
      const id = this.compose('ps', '-q', service).trim(), part = service === 'db' ? 'db' : 'app'
      if (!id) continue // a step that is done, such as migrations
      out[part] += memoryMB(id)
      const [, n, unit] = /^([\d.]+)(\w+)/.exec(sh('docker', 'stats', '--no-stream', '--format', '{{.MemUsage}}', id))
      out.docker += Number(n) * ({ KiB: 1 / 1024, MiB: 1, GiB: 1024 }[unit] ?? 0)
    }
    return { ...out, total: out.app + out.db }
  }
}
