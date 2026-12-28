// Starts a server on a copy of the same data, and talks to it.
import { spawn } from 'node:child_process'
import { cpSync, existsSync, mkdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import http from 'node:http'
import { setTimeout as sleep } from 'node:timers/promises'
import { gunzipSync } from 'node:zlib'

export const out = process.env.OUT ?? new URL('./out/', import.meta.url).pathname
/** Programs to compare: out/bin/<name>. */
export const program = (name) => `${out}/bin/${name}`

export async function start(name, port, { data, cores, env = {}, empty = false } = {}) {
  data ??= `${out}/run/${name}-${port}`
  rmSync(data, { recursive: true, force: true })
  if (!empty && existsSync(out + '/seed')) cpSync(out + '/seed', data, { recursive: true })
  mkdirSync(data + '/files', { recursive: true })
  const command = cores ? ['taskset', '-c', cores, program(name)] : [program(name)]
  const began = process.hrtime.bigint()
  const child = spawn(command[0], command.slice(1), { stdio: ['ignore', 'ignore', process.env.LOG ? 'inherit' : 'ignore'], env: { PATH: process.env.PATH, GOMEMLIMIT: '32MiB', BOARDIE_URL: `http://localhost:${port}`, BOARDIE_LISTEN: `127.0.0.1:${port}`, BOARDIE_DATABASE_URL: `sqlite:${data}/boardie.db`, BOARDIE_FILES: data + '/files', BOARDIE_REQUESTS_PER_MINUTE: '100000000', ...env } })
  const kill = () => child.kill('SIGKILL')
  process.on('exit', kill)
  let died = false
  child.on('exit', () => { died = true })
  const agent = new http.Agent({ keepAlive: true, maxSockets: 512 })
  const s = { name, port, data, pid: child.pid, agent, key: '', send: (...a) => send(s, ...a) }
  for (let i = 0; ; i++) {
    if (await send(s, 'GET', '/healthz').then((r) => r.status === 200, () => false)) break
    if (died || i > 3000) throw new Error(`${name} didn't start`)
    await sleep(2)
  }
  s.started = Number(process.hrtime.bigint() - began) / 1e6
  s.stop = () => new Promise((ok) => { process.off('exit', kill); agent.destroy(); if (died) return ok(); child.on('exit', ok); child.kill('SIGTERM'); setTimeout(kill, 3000).unref() })
  return s
}

/** One request. `raw` leaves the answer as it came, so that reading it costs little. */
export function send(s, method, path, body, { headers = {}, raw = false, gzip = true, from } = {}) {
  return new Promise((ok, fail) => {
    const b = body === undefined ? undefined : typeof body === 'string' ? body : JSON.stringify(body)
    const r = http.request({ host: '127.0.0.1', port: s.port, method, path, ...(from ? { localAddress: from, agent: false } : { agent: s.agent }), headers: { Host: `localhost:${s.port}`, ...(gzip && { 'Accept-Encoding': 'gzip' }), ...(s.key && { Authorization: 'Bearer ' + s.key }), ...(b !== undefined && { 'Content-Type': 'application/json', 'Content-Length': Buffer.byteLength(b) }), ...headers } }, (res) => {
      const parts = []
      res.on('data', (d) => parts.push(d))
      res.on('error', fail)
      res.on('end', () => {
        const bytes = Buffer.concat(parts), a = { status: res.statusCode, headers: res.headers, size: bytes.length }
        if (!raw) {
          a.bytes = bytes
          a.text = (res.headers['content-encoding'] === 'gzip' ? gunzipSync(bytes) : bytes).toString()
          try { a.json = JSON.parse(a.text) } catch {}
        }
        ok(a)
      })
    })
    r.on('error', fail)
    r.end(b)
  })
}

/** Follows the live stream and collects what it says. */
export function follow(s, query, on, headers = {}) {
  const r = http.request({ host: '127.0.0.1', port: s.port, path: '/api/v1/events' + query, agent: false, headers: { Host: `localhost:${s.port}`, ...(s.key && { Authorization: 'Bearer ' + s.key }), ...headers } }, (res) => {
    let text = ''
    res.on('data', (d) => {
      text += d
      for (let i; (i = text.indexOf('\n\n')) >= 0; text = text.slice(i + 2)) {
        const f = Object.fromEntries(text.slice(0, i).split('\n').map((l) => [l.slice(0, l.indexOf(':')), l.slice(l.indexOf(':') + 1).trim()]))
        on(f)
      }
    })
    res.on('error', () => {})
  })
  r.on('error', () => {})
  r.end()
  return () => r.destroy()
}

export const known = () => JSON.parse(readFileSync(out + '/known.json', 'utf8'))
export const remember = (v) => writeFileSync(out + '/known.json', JSON.stringify(v))
