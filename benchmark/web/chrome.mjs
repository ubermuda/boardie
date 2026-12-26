// A plain Chrome, steered over its own protocol. Playwright does work of its own in every new
// process, which would count as time that the app takes.
import { spawn } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import http from 'node:http'
import { tmpdir } from 'node:os'
import { setTimeout as sleep } from 'node:timers/promises'

const elsewhere = 'http://127.0.0.1:8097/'
export const devices = {
  computer: { width: 1600, height: 1000, scale: 1, mobile: false, slow: 1 },
  phone: { width: 390, height: 844, scale: 2, mobile: true, slow: 4 }, // four times slower, about a mid-range phone
}

/** Runs in the page, before the app. */
function inPage() {
  const b = window.bench = { frames: [], after: {}, on: false }
  const painted = (go) => requestAnimationFrame(() => { const c = new MessageChannel(); c.port1.onmessage = () => go(performance.now()); c.port2.postMessage(0) })
  // How long after an event the page shows what it did.
  const heard = (what, at) => painted((t) => { (b.after[what] ??= []).push(t - at) })
  for (const type of ['pointermove', 'pointerup', 'keydown']) addEventListener(type, (e) => { if (b.on) heard(type, e.timeStamp) }, true)
  const add = EventSource.prototype.addEventListener
  EventSource.prototype.addEventListener = function (type, fn, ...rest) { return add.call(this, type, type !== 'change' ? fn : (e) => { const at = performance.now(); fn(e); b.lastChange = JSON.parse(e.data).seq; if (b.on) { (b.after.took ??= []).push(performance.now() - at); heard('change', at) } }, ...rest) }
  // Some versions add more cards after the first ones show. This is when the last came, and the longest frame until then.
  const cards = document.getElementsByClassName('card')
  let count = 0, before = 0, longest = 0
  const frame = (t) => {
    if (b.on) b.frames.push(t)
    if (b.done) longest = Math.max(longest, t - before)
    if (cards.length !== count && !b.on) { count = cards.length; b.filled = t; b.longest = longest }
    before = t
    // Asking for frames makes the browser look at every card each time, so this stops when it isn't needed.
    if (!b.quiet) requestAnimationFrame(frame)
  }
  b.loud = () => { b.quiet = false; requestAnimationFrame(frame) }
  requestAnimationFrame(frame)
  const look = () => {
    const all = [...document.querySelectorAll('[data-list]')]
    if (all.length >= 5 && all.every((l) => { const c = l.querySelectorAll('[data-card]'); return c.length >= 5 && c[4].getBoundingClientRect().height > 0 })) requestAnimationFrame((t) => { b.shown = t; requestAnimationFrame((t) => { b.done = t }) })
    else requestAnimationFrame(look)
  }
  requestAnimationFrame(look)
}

export class Chrome {
  waiting = new Map(); id = 0; told = new Set()
  static async open(cookie, device = 'computer') {
    const c = new Chrome()
    c.device = devices[device]
    c.site = http.createServer((_, res) => res.writeHead(200, { 'Content-Type': 'text/html' }).end('<title>Another site</title>')).listen(8097, '127.0.0.1')
    c.profile = mkdtempSync(`${tmpdir()}/bench-chrome-`)
    c.process = spawn(process.env.CHROME ?? '/usr/bin/google-chrome', ['--headless=new', '--no-sandbox', '--remote-debugging-port=0', `--user-data-dir=${c.profile}`, '--window-size=1600,1000', '--lang=en-US', '--no-first-run', '--disable-background-networking', '--disable-component-update', '--disable-features=BackForwardCache', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] })
    process.on('exit', () => c.process.kill())
    const address = await new Promise((ok, bad) => {
      let said = ''
      c.process.stderr.on('data', (d) => { said += d; const m = /ws:\/\/([^/]+)/.exec(said); if (m) ok(m[1]) })
      c.process.on('exit', () => bad(new Error('Chrome stopped: ' + said)))
    })
    const page = (await (await fetch(`http://${address}/json/list`)).json()).find((t) => t.type === 'page')
    c.socket = new WebSocket(page.webSocketDebuggerUrl)
    await new Promise((ok) => { c.socket.onopen = ok })
    c.socket.onmessage = ({ data }) => { const m = JSON.parse(data); if (m.id) { c.waiting.get(m.id)?.(m); c.waiting.delete(m.id) } else for (const f of c.told) f(m) }
    for (const d of ['Page', 'Runtime', 'Performance']) await c.send(d + '.enable')
    const { width, height, scale, mobile, slow } = c.device
    await c.send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: scale, mobile })
    if (mobile) await c.send('Emulation.setTouchEmulationEnabled', { enabled: true })
    await c.send('Emulation.setCPUThrottlingRate', { rate: slow })
    const [name, value] = cookie.split(/=(.*)/)
    await c.send('Network.setCookies', { cookies: [{ name, value, path: '/', url: 'http://localhost' }] })
    await c.send('Page.addScriptToEvaluateOnNewDocument', { source: `if (location.hostname === 'localhost') (${inPage})()` })
    return c
  }
  send(method, params = {}) {
    return new Promise((ok, bad) => {
      this.waiting.set(++this.id, (m) => m.error ? bad(new Error(`${method}: ${m.error.message}`)) : ok(m.result))
      this.socket.send(JSON.stringify({ id: this.id, method, params }))
    })
  }
  async run(expression) {
    const r = await this.send('Runtime.evaluate', { expression, returnByValue: true, awaitPromise: true })
    if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text)
    return r.result.value
  }
  /** How long the page has worked so far, in ms. */
  async work() {
    const m = Object.fromEntries((await this.send('Performance.getMetrics')).metrics.map((x) => [x.name, x.value]))
    return { task: m.TaskDuration * 1000, script: m.ScriptDuration * 1000, style: m.RecalcStyleDuration * 1000, layout: m.LayoutDuration * 1000, nodes: m.Nodes, heap: m.JSHeapUsedSize / 2 ** 20 }
  }
  /** Opens a board from another site, and says when each step was done. */
  async show(url, after = 0) {
    await this.send('Page.navigate', { url: elsewhere })
    await sleep(60)
    await this.send('Page.navigate', { url })
    for (const from = performance.now(); performance.now() - from < 20_000; await sleep(25)) {
      const got = await this.run(`(() => {
        if (!window.bench?.done) return
        const n = performance.getEntriesByType('navigation')[0], m = (x) => performance.getEntriesByName(x)[0]?.startTime
        return { answered: n.responseStart, received: n.responseEnd, read: m('read'), known: m('known'), made: m('made'), shown: bench.shown, done: bench.done }
      })()`).catch(() => null)
      if (got) {
        if (after) { await sleep(after); Object.assign(got, await this.run('({ filled: bench.filled, longest: bench.longest })')) }
        return got
      }
    }
    throw new Error(url + " didn't show")
  }
  async close() {
    const gone = new Promise((ok) => this.process.on('exit', ok))
    this.process.kill()
    await gone
    this.socket.close(); this.site.close()
    await sleep(300) // its helpers still write
    rmSync(this.profile, { recursive: true, force: true, maxRetries: 10, retryDelay: 200 })
  }
}

export const median = (all, at = .5) => { const s = all.filter((x) => Number.isFinite(x)).sort((a, b) => a - b); return s.length ? s[Math.min(s.length - 1, Math.floor(s.length * at))] : NaN }
