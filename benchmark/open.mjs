// Opens boards in a plain Chrome. Playwright does work of its own in every new process, and Chrome
// starts one for each visit to some apps but not to others, so the times would not compare.
import { spawn } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import http from 'node:http'
import { tmpdir } from 'node:os'
import { chromePath, watcher } from './browser.mjs'
import { base, sleep } from './lib.mjs'

/** Runs in the page. Keeps the first time something is told, also if the page loads itself again. */
function keep() {
  window.tell = (what, at) => { sessionStorage['told ' + what] ??= at }
}

const elsewhere = 'http://127.0.0.1:8097/'

export class Opener {
  /** With the session of a browser that is signed in. */
  static async open(app, first, session) {
    const o = new Opener()
    // Every visit comes from another site, as it does from a new tab or a bookmark.
    o.site = http.createServer((_, res) => res.writeHead(200, { 'Content-Type': 'text/html' }).end('<title>Another site</title>')).listen(8097, '127.0.0.1')
    o.profile = mkdtempSync(`${tmpdir()}/bench-chrome-`)
    o.chrome = spawn(chromePath, ['--headless=new', '--no-sandbox', '--remote-debugging-port=0', `--user-data-dir=${o.profile}`, '--window-size=1600,1000', '--lang=en-US', '--no-first-run', '--disable-background-networking', 'about:blank'], { stdio: ['ignore', 'ignore', 'pipe'] })
    const address = await new Promise((ok, bad) => {
      let said = ''
      o.chrome.stderr.on('data', (d) => { said += d; const m = /ws:\/\/([^/]+)/.exec(said); if (m) ok(m[1]) })
      o.chrome.on('exit', () => bad(new Error(`Chrome stopped: ${said}`)))
    })
    const page = (await (await fetch(`http://${address}/json/list`)).json()).find((t) => t.type === 'page')
    o.socket = new WebSocket(page.webSocketDebuggerUrl)
    await new Promise((ok) => { o.socket.onopen = ok })
    o.socket.onmessage = ({ data }) => { const m = JSON.parse(data); o.waiting.get(m.id)?.(m); o.waiting.delete(m.id) }
    await o.send('Page.enable')
    await o.send('Emulation.setDeviceMetricsOverride', { width: 1600, height: 1000, deviceScaleFactor: 1, mobile: false })
    await o.send('Network.setCookies', { cookies: session.cookies.map(({ name, value, path }) => ({ name, value, path, url: base })) })
    await o.go(base + first.path)
    for (const { name, value } of session.origins.find((x) => x.origin === base)?.localStorage ?? []) await o.run(`localStorage.setItem(${JSON.stringify(name)}, ${JSON.stringify(value)})`)
    const ui = JSON.stringify({ list: app.ui.list, card: app.ui.card })
    await o.send('Page.addScriptToEvaluateOnNewDocument', { source: `(${keep})(); (${watcher})(${ui})` })
    await o.show(first)
    return o
  }
  waiting = new Map(); id = 0
  send(method, params = {}) {
    return new Promise((ok, bad) => {
      this.waiting.set(++this.id, (m) => m.error ? bad(new Error(`${method}: ${m.error.message}`)) : ok(m.result))
      this.socket.send(JSON.stringify({ id: this.id, method, params }))
    })
  }
  async run(expression) { return (await this.send('Runtime.evaluate', { expression })).result.value }
  async go(url) { await this.send('Page.navigate', { url }); await sleep(300) }
  async close() {
    const gone = new Promise((ok) => this.chrome.on('exit', ok))
    this.chrome.kill()
    await gone
    this.socket.close()
    this.site.close()
    rmSync(this.profile, { recursive: true, force: true, maxRetries: 5 })
  }

  /** Opens a board and gives back the ms until its cards show. */
  async show(board, cold = false) {
    await this.go(elsewhere)
    if (cold) {
      await this.send('Network.clearBrowserCache')
      await this.send('Storage.clearDataForOrigin', { origin: base, storageTypes: 'service_workers,cache_storage' })
    }
    await this.go(base + board.path)
    for (const from = performance.now(); performance.now() - from < 60_000; await sleep(50)) {
      const told = await this.run(`location.origin === ${JSON.stringify(base)} && sessionStorage['told board'] ? sessionStorage['told board'] - sessionStorage['told opened'] : 0`)
      if (!told) continue
      await sleep(cold ? 1000 : 300) // for what the app still does in the background
      await this.run(`delete sessionStorage['told board']; delete sessionStorage['told opened']`)
      return told
    }
    throw new Error("the board didn't show")
  }
}
