// What every part of the benchmark shares.
import { execFileSync } from 'node:child_process'
import { readFileSync } from 'node:fs'
import { setTimeout as sleep } from 'node:timers/promises'

export { sleep }
export const base = 'http://localhost:8099'
export const user = { email: 'sam@example.com', name: 'sam', password: 'correct horse battery' }
export const lists = ['Ideas', 'Next', 'Doing', 'Review', 'Done']
export const title = (n) => `Card ${String(n).padStart(4, '0')} with a title of a normal length`
export const text = 'Two short sentences that say what has to happen before this card is finished. They are about as long as what people write on a card that needs a little more than its title.'

export const sh = (cmd, ...args) => execFileSync(cmd, args, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'pipe'] })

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

export class Stack {
  constructor(name) { this.name = name }
  compose(...args) { return sh('docker', 'compose', '-p', 'bench', '-f', `apps/${this.name}.yaml`, '--project-directory', '.', ...args) }
  services() { return this.compose('config', '--services').trim().split('\n') }
  clean() { this.compose('down', '-v', '--remove-orphans', '-t', '30') }
  down() { this.compose('down', '-t', '30') }

  /** Starts the database, then the app. Gives back how many ms the app took to answer. */
  async start(ready) {
    this.compose('create')
    if (this.services().includes('db')) {
      this.compose('start', 'db')
      const test = { planka: 'pg_isready -h localhost', wekan: "bash -c '</dev/tcp/127.0.0.1/27017'" }[this.name] ?? 'pg_isready -h localhost'
      for (let good = 0; good < 3;) {
        try { this.compose('exec', '-T', 'db', 'sh', '-c', test); good++ } catch { good = 0 }
        await sleep(300)
      }
      await sleep(2000)
    }
    const id = this.compose('ps', '-aq', 'app').trim()
    const at = performance.now()
    sh('docker', 'start', id)
    for (;;) {
      try { if ((await fetch(base + ready, { signal: AbortSignal.timeout(5000) })).ok) return performance.now() - at } catch {}
      if (performance.now() - at > 180_000) throw new Error(`${this.name} didn't start\n${this.compose('logs', '--tail', '40')}`)
      await sleep(10)
    }
  }

  /** Memory in MB of all processes of the app and its database, shared memory counted once. */
  memory() {
    const out = { app: 0, db: 0, docker: 0 }
    for (const service of this.services()) {
      const id = this.compose('ps', '-q', service).trim()
      for (const pid of sh('docker', 'top', id, '-eo', 'pid').trim().split('\n').slice(1)) {
        try { out[service] += Number(/^Pss:\s+(\d+)/m.exec(readFileSync(`/proc/${pid.trim()}/smaps_rollup`, 'utf8'))?.[1] ?? 0) / 1024 } catch {}
      }
      const [, n, unit] = /^([\d.]+)(\w+)/.exec(sh('docker', 'stats', '--no-stream', '--format', '{{.MemUsage}}', id))
      out.docker += Number(n) * ({ KiB: 1 / 1024, MiB: 1, GiB: 1024 }[unit] ?? 0)
    }
    return { ...out, total: out.app + out.db }
  }
}
