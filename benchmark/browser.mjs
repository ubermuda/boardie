// Signs in to the apps, and moves and adds cards with the mouse and keyboard.
import net from 'node:net'
import { chromium } from 'playwright-core'
import { base, sleep } from './lib.mjs'

export const chromePath = process.env.CHROME ?? (process.platform === 'darwin' ? '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' : '/usr/bin/google-chrome')

/** Runs in the page. Notes the moment when a board shows, or when a card with a title does. */
export function watcher({ list, card }) {
  const now = () => performance.timeOrigin + performance.now()
  // Two frames later, what was found has been drawn.
  const drawn = (what) => requestAnimationFrame(() => requestAnimationFrame(() => window.tell(what, now())))
  window.tell('opened', performance.timeOrigin)
  window.startWatching = (title) => {
    const look = () => {
      for (const c of document.querySelectorAll(card)) if (c.textContent.includes(title)) { sessionStorage.removeItem('want'); return drawn('card') }
      requestAnimationFrame(look)
    }
    look()
  }
  // Apps that use the browser's own dragging get no pointerup, but a drop.
  for (const type of ['pointerup', 'drop']) addEventListener(type, () => sessionStorage.setItem('let go', now()), true)
  addEventListener('keydown', (e) => { if (e.key === 'Enter') sessionStorage.setItem('enter', now()) }, true)
  const want = sessionStorage.getItem('want')
  if (want) window.startWatching(want)
  const look = () => {
    const all = [...document.querySelectorAll(list)].slice(0, 5)
    const full = all.length === 5 && all.every((l) => { const c = l.querySelectorAll(card); return c.length >= 5 && c[4].textContent.trim() && c[4].getBoundingClientRect().height > 0 })
    if (full) drawn('board')
    else requestAnimationFrame(look)
  }
  requestAnimationFrame(look)
}

/** Which changes the page sent to the server, and when each was answered. */
class Writes {
  open = new Map(); done = []; offset = 0; last = 0
  constructor(cdp) {
    cdp.on('Network.requestWillBeSent', (e) => { this.offset = e.wallTime - e.timestamp; if (!/^(GET|HEAD|OPTIONS)$/.test(e.request.method) && !/sockjs|heartbeat/.test(e.request.url)) this.begin(e.requestId) })
    cdp.on('Network.loadingFinished', (e) => this.end(e.requestId, e.timestamp))
    cdp.on('Network.loadingFailed', (e) => this.end(e.requestId, e.timestamp))
    cdp.on('Network.webSocketFrameSent', ({ response: { payloadData: p } }) => {
      const io = /^42(?:\/[^,]*,)?(\d+)\["(?!get)/.exec(p) // Socket.IO, used by Planka
      if (io) this.begin('io' + io[1])
      for (const m of ddp(p)) if (m.msg === 'method') this.begin('ddp' + m.id) // Meteor, used by WeKan
    })
    cdp.on('Network.webSocketFrameReceived', ({ timestamp, response: { payloadData: p } }) => {
      const io = /^43(?:\/[^,]*,)?(\d+)\[/.exec(p)
      if (io) this.end('io' + io[1], timestamp)
      for (const m of ddp(p)) if (m.msg === 'result') this.end('ddp' + m.id, timestamp)
    })
  }
  begin(id) { this.open.set(id, true); this.last = performance.now() }
  end(id, timestamp) { if (this.open.delete(id)) { this.done.push((timestamp + this.offset) * 1000); this.last = performance.now() } }
  reset() { this.done = []; this.open.clear() }
  /** When the last change was answered, once nothing more has been sent for a while. */
  async saved() {
    for (const from = performance.now(); performance.now() - from < 30_000; await sleep(20)) if (this.done.length && !this.open.size && performance.now() - this.last > 400) return Math.max(...this.done)
    throw new Error('nothing was saved')
  }
}
function ddp(p) {
  if (!/^a?\[/.test(p) || !p.includes('msg')) return []
  try { return JSON.parse(p.replace(/^a/, '')).map((m) => JSON.parse(m)) } catch { return [] }
}

/** Passes everything on to the app and counts the bytes that come back. */
export async function counter() {
  const count = { bytes: 0 }
  const server = net.createServer((from) => {
    const to = net.connect(8099, '127.0.0.1')
    to.on('data', (d) => { count.bytes += d.length })
    from.pipe(to).pipe(from)
    for (const s of [from, to]) s.on('error', () => { from.destroy(); to.destroy() })
  })
  await new Promise((ok) => server.listen(8098, '127.0.0.1', ok))
  count.close = () => server.close()
  return count
}

export class Browser {
  /** With the session of another browser, it is signed in already and its bytes are counted. */
  static async open(app, first, session) {
    const b = new Browser()
    b.app = app
    b.chrome = await chromium.launch({ executablePath: chromePath, args: ['--no-sandbox', ...session ? ['--host-resolver-rules=MAP localhost:8099 127.0.0.1:8098'] : []] })
    b.page = await (await b.chrome.newContext({ viewport: { width: 1600, height: 1000 }, locale: 'en-US', storageState: session })).newPage()
    b.page.setDefaultTimeout(20_000)
    b.cdp = await b.page.context().newCDPSession(b.page)
    await b.cdp.send('Network.enable')
    b.writes = new Writes(b.cdp)
    // The first time something is told counts, also if the page loads itself again.
    await b.page.exposeBinding('tell', (_, what, at) => { b.told[what] ??= at })
    await b.page.addInitScript(watcher, { list: app.ui.list, card: app.ui.card })
    if (!session) {
      await b.page.goto(base + first.path)
      await app.ui.signIn(b.page)
      await sleep(2500)
    }
    await b.show(first)
    return b
  }
  told = {}
  session() { return this.page.context().storageState() }
  close() { return this.chrome.close() }
  async heard(what) {
    for (const from = performance.now(); performance.now() - from < 30_000; await sleep(20)) if (this.told[what]) return this.told[what]
    throw new Error(`the ${what} didn't show`)
  }

  /** Opens a board and waits until its cards show. How long that takes is measured in open.mjs. */
  async show(board, cold = false) {
    await this.page.goto('about:blank')
    if (cold) {
      await this.cdp.send('Network.clearBrowserCache')
      await this.cdp.send('Storage.clearDataForOrigin', { origin: base, storageTypes: 'service_workers,cache_storage' })
    }
    await sleep(300)
    this.told = {}
    await this.page.goto(base + board.path, { waitUntil: 'commit' })
    await this.heard('board')
    await sleep(cold ? 1000 : 300) // for what the app still does in the background
  }

  at(type) { return this.page.evaluate((t) => Number(sessionStorage.getItem(t)), type) }

  /** Drags the first card of one list to the top of another. Gives back the ms from letting go to saved. */
  async move(from, to) {
    const { list, card } = this.app.ui
    const place = (l) => this.page.evaluate(([list, card, l]) => {
      const c = document.querySelectorAll(list)[l].querySelector(card), r = c.getBoundingClientRect()
      return { x: r.x + r.width / 2, y: r.y + r.height / 2, top: r.y, title: /Card \d{4}|New card [\d-]+/.exec(c.textContent)[0] }
    }, [list, card, l])
    const a = await place(from), b = await place(to), { mouse } = this.page
    this.writes.reset()
    await mouse.move(a.x, a.y)
    await mouse.down()
    await mouse.move(a.x + 12, a.y + 4, { steps: 4 })
    await mouse.move(b.x, b.top + 8, { steps: 15 })
    await sleep(600)
    await mouse.move(b.x + 1, b.top + 6, { steps: 2 })
    await sleep(200)
    await mouse.up()
    const saved = await this.writes.saved()
    await sleep(200)
    if ((await place(to)).title !== a.title) throw new Error(`${a.title} isn't at the top of list ${to + 1}, but ${(await place(to)).title} is`)
    return { saved: saved - await this.at('let go') }
  }

  /** Types a title in the app's own form. Gives back the ms from Enter to shown, and to saved. */
  async add(title) {
    await this.app.ui.before?.(this.page, 1)
    const field = this.page.locator(this.app.ui.field).first()
    if (!await field.isVisible()) await this.app.ui.open(this.page, 1)
    await field.fill(title)
    this.writes.reset()
    delete this.told.card
    await this.page.evaluate((t) => { sessionStorage.setItem('want', t); window.startWatching(t) }, title)
    if (this.app.ui.button) await this.page.locator(this.app.ui.button).first().click() // Enter doesn't add a card in every app
    else await this.page.keyboard.press(this.app.ui.submit ?? 'Enter')
    const shown = await this.heard('card')
    const saved = await this.writes.saved(), at = await this.at(this.app.ui.button ? 'let go' : 'enter')
    return { shown: shown - at, saved: saved - at }
  }
}
