// Runs the command line tool against small servers of its own: through proxies, after redirects, and
// with a certificate authority that only this test knows.
//   node scripts/cli-network.mjs [program] [part of a name]
// It needs openssl.
import { execFileSync, spawn } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import http from 'node:http'
import https from 'node:https'
import net from 'node:net'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

const program = resolve(process.argv[2] ?? 'bin/cli/boardie-cli'), only = process.argv[3] ?? ''
const tmp = mkdtempSync(join(tmpdir(), 'cli-network-')), key = 'the-secret-key'
process.on('exit', () => rmSync(tmp, { recursive: true, force: true }))

const openssl = (...args) => execFileSync('openssl', args, { cwd: tmp, stdio: 'pipe' })
writeFileSync(join(tmp, 'names'), 'subjectAltName=DNS:localhost,DNS:boardie.test,IP:127.0.0.1\n')
openssl('req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2', '-subj', '/CN=An own authority', '-keyout', 'ca.key', '-out', 'ca.pem')
openssl('req', '-newkey', 'ec', '-pkeyopt', 'ec_paramgen_curve:P-256', '-nodes', '-subj', '/CN=boardie.test', '-keyout', 'server.key', '-out', 'server.csr')
openssl('x509', '-req', '-in', 'server.csr', '-CA', 'ca.pem', '-CAkey', 'ca.key', '-CAcreateserial', '-days', '2', '-extfile', 'names', '-out', 'server.pem')
const own = { SSL_CERT_FILE: join(tmp, 'ca.pem') }
mkdirSync(join(tmp, 'authorities'))
writeFileSync(join(tmp, 'authorities/own.pem'), readFileSync(join(tmp, 'ca.pem')))

let seen = [], tunnels = []
const listen = (s) => new Promise((ok) => s.listen(0, '127.0.0.1', () => ok(s.address().port)))
const body = async (q) => { const all = []; for await (const d of q) all.push(d); return Buffer.concat(all) }
const answer = (r, status, value) => r.writeHead(status, { 'Content-Type': 'application/json' }).end(JSON.stringify(value))
/** Notes every request, and what came with it. */
const server = (name, handle) => async (q, r) => {
  const one = { at: name, method: q.method, path: q.url, key: q.headers.authorization, proxyKey: q.headers['proxy-authorization'], body: undefined }
  seen.push(one)
  if (!handle.early) one.body = await body(q)
  handle(q, r, one)
}
const boardie = (q, r, one) => {
  if (one.key !== 'Bearer ' + key && !q.url.startsWith('/oauth/')) return answer(r, 401, { detail: 'Sign in first.' })
  if (q.url.startsWith('/api/v1/events')) {
    r.writeHead(200, { 'Content-Type': 'text/event-stream' })
    return r.write('event: hello\ndata: {"seq":1,"before":1}\n\nevent: reset\ndata: {"seq":7}\n\n')
  }
  if (q.url === '/api/v1/session') return answer(r, 200, { person: { id: '0190a000-0000-7000-8000-000000000001', name: 'Linda' } })
  if (q.method === 'GET') return answer(r, 200, [])
  answer(r, 200, { id: '0190a000-0000-7000-8000-000000000002', name: 'Garden', code: 'GAR', title: 'x' })
}
const tls = { key: readFileSync(join(tmp, 'server.key')), cert: readFileSync(join(tmp, 'server.pem')) }
const plain = await listen(http.createServer(server('http', boardie)))
const secure = await listen(https.createServer(tls, server('https', boardie)))
const other = await listen(http.createServer(server('other', boardie)))
/** A server that only sends to another address. */
const sends = async (status, to, options) => {
  const handle = (q, r) => {
    // Some servers answer, and end the connection, before they have read all of it.
    if (options?.early) { r.shouldKeepAlive = false; q.pause(); setTimeout(() => q.socket.destroy(), 200) }
    r.writeHead(status, { Location: to(q.url) }).end('Moved')
  }
  handle.early = options?.early
  return listen(options?.tls ? https.createServer(tls, server('redirect', handle)) : http.createServer(server('redirect', handle)))
}

/** A proxy that knows boardie.test, and asks for a password when it has one. */
const proxy = async (password) => {
  const allowed = (q, refuse) => !password || q.headers['proxy-authorization'] === 'Basic ' + Buffer.from(password).toString('base64') || refuse()
  const s = http.createServer(async (q, r) => {
    tunnels.push({ method: q.method, url: q.url, key: q.headers.authorization })
    if (allowed(q, () => { r.writeHead(407).end() }) !== true) return
    const u = new URL(q.url)
    const forward = http.request({ host: '127.0.0.1', port: plain, method: q.method, path: u.pathname + u.search, headers: { ...q.headers, 'x-through': 'proxy' } }, (a) => { r.writeHead(a.statusCode, a.headers); a.pipe(r) })
    q.pipe(forward)
  })
  s.on('connect', (q, socket, head) => {
    tunnels.push({ method: 'CONNECT', url: q.url, key: q.headers.authorization })
    if (allowed(q, () => { socket.end('HTTP/1.1 407 Proxy Authentication Required\r\nContent-Length: 0\r\n\r\n') }) !== true) return
    const to = net.connect(q.url.endsWith(':443') ? secure : Number(q.url.split(':').pop()), '127.0.0.1', () => {
      socket.write('HTTP/1.1 200 Connection established\r\nX-Some: header\r\n\r\n')
      to.write(head); to.pipe(socket); socket.pipe(to)
    })
    for (const x of [to, socket]) x.on('error', () => { to.destroy(); socket.destroy() })
  })
  return listen(s)
}
const free = await proxy(), locked = await proxy('linda:p@ss word')
const through = (port) => `http://127.0.0.1:${port}`

const run = (url, env, ...args) => new Promise((ok) => {
  seen = []; tunnels = []
  const child = spawn(program, args, { env: { PATH: process.env.PATH, HOME: tmp, BOARDIE_URL: url, BOARDIE_KEY: key, ...env } })
  let out = '', err = ''
  child.stdout.on('data', (d) => (out += d)); child.stderr.on('data', (d) => (err += d))
  const late = setTimeout(() => child.kill('SIGKILL'), 10_000)
  child.on('close', (code) => { clearTimeout(late); ok({ code, out, err }) })
})

let wrong = 0, count = 0
const test = async (name, fn) => {
  if (!name.includes(only)) return
  count++
  const say = []
  const expect = (ok, what) => { if (!ok) say.push(what) }
  let r
  try { r = await fn(expect) } catch (e) { say.push(String(e)) }
  if (say.length) wrong++
  console.log(`${say.length ? 'FAILED' : 'ok    '} ${name}${say.length ? `: ${say.join(', ')}\n       ${JSON.stringify({ ...r, seen, tunnels }, (k, v) => (k === 'body' ? undefined : v))}` : ''}`)
}
const works = (r, expect) => { expect(r.code === 0, `exit ${r.code}`); return r }
const at = (name) => seen.filter((x) => x.at === name)

// Certificates
await test('an authority in SSL_CERT_FILE', async (expect) => works(await run(`https://localhost:${secure}`, own, 'board', 'list'), expect))
await test('an authority in SSL_CERT_DIR', async (expect) => works(await run(`https://127.0.0.1:${secure}`, { SSL_CERT_FILE: join(tmp, 'none'), SSL_CERT_DIR: join(tmp, 'authorities') }, 'board', 'list'), expect))
await test('an unknown authority is refused', async (expect) => {
  const r = await run(`https://localhost:${secure}`, {}, 'board', 'list')
  expect(r.code === 1 && seen.length === 0, 'it was trusted')
  return r
})

// Proxies
await test('HTTPS_PROXY', async (expect) => {
  const r = works(await run('https://boardie.test', { ...own, HTTPS_PROXY: through(free) }, 'board', 'list'), expect)
  expect(tunnels[0]?.method === 'CONNECT' && tunnels[0].url === 'boardie.test:443', 'no tunnel')
  expect(at('https')[0]?.key && !tunnels.some((t) => t.key), 'the proxy saw the key')
  return r
})
await test('https_proxy without http://, for a command with several requests', async (expect) => works(await run('https://boardie.test', { ...own, https_proxy: `127.0.0.1:${free}` }, 'board', 'add', 'Garden'), expect))
await test('HTTP_PROXY', async (expect) => {
  const r = works(await run('http://boardie.test', { HTTP_PROXY: through(free) }, 'board', 'list'), expect)
  expect(tunnels[0]?.url === 'http://boardie.test/api/v1/boards', 'not through the proxy')
  return r
})
await test('HTTP_PROXY is not for https', async (expect) => { const r = await run(`https://localhost:${secure}`, { ...own, HTTP_PROXY: through(1) }, 'board', 'list'); return works(r, expect) })
for (const [scheme, name] of [['https', 'HTTPS_PROXY'], ['http', 'HTTP_PROXY']]) {
  await test(`a password for the proxy, ${scheme}`, async (expect) => {
    const r = works(await run(`${scheme}://boardie.test`, { ...own, [name]: `http://linda:p%40ss%20word@127.0.0.1:${locked}` }, 'board', 'list'), expect)
    expect(!seen.some((x) => scheme === 'https' && x.proxyKey), 'Boardie saw the password')
    return r
  })
  await test(`a proxy that refuses, ${scheme}`, async (expect) => {
    const r = await run(`${scheme}://boardie.test`, { ...own, [name]: through(locked) }, 'board', 'list')
    expect(r.code === 1 && seen.length === 0 && /407/.test(r.err), 'no clear message')
    expect(!tunnels.some((t) => scheme === 'https' && (t.key || t.method !== 'CONNECT')), 'the proxy saw the key')
    return r
  })
}
await test('a proxy that is gone', async (expect) => { const r = await run('https://boardie.test', { ...own, HTTPS_PROXY: through(1) }, 'board', 'list'); expect(r.code === 1 && r.err.includes('proxy'), 'no clear message'); return r })
await test('localhost never goes through a proxy', async (expect) => {
  const r = works(await run(`http://localhost:${plain}`, { HTTP_PROXY: through(free) }, 'board', 'list'), expect)
  expect(!tunnels.length, 'it did')
  return r
})
for (const [value, used] of [['boardie.test', false], ['.test', false], ['*.test', false], ['a.example, test', false], ['*', false], ['boardie.test:443', false], ['boardie.test:80', true], ['.boardie.test', true], ['oardie.test', true]]) {
  await test(`NO_PROXY=${value}`, async (expect) => {
    const r = await run('https://boardie.test', { ...own, HTTPS_PROXY: through(free), NO_PROXY: value }, 'board', 'list')
    expect(!!tunnels.length === used, used ? 'not through the proxy' : 'through the proxy')
    return r
  })
}
await test('NO_PROXY with a range of addresses', async (expect) => {
  const r = await run('http://192.0.2.7:9', { HTTP_PROXY: through(free), NO_PROXY: '10.0.0.0/8' }, 'board', 'list')
  expect(tunnels.length === 1, 'not through the proxy')
  return r
})
await test('watch through a proxy', async (expect) => {
  const r = works(await run('https://boardie.test', { ...own, HTTPS_PROXY: through(free) }, 'watch', '--once', '--json'), expect)
  expect(r.out.includes('"seq":7'), 'no event')
  return r
})

// Redirects
const up = (path) => `https://127.0.0.1:${secure}${path}`
for (const status of [301, 302, 307, 308]) {
  const port = await sends(status, up)
  await test(`${status} from http to https`, async (expect) => {
    const r = works(await run(`http://127.0.0.1:${port}`, own, 'board', 'list'), expect)
    expect(at('https')[0]?.path === '/api/v1/boards' && at('https')[0].key, 'the request changed')
    return r
  })
  await test(`${status} for a change`, async (expect) => {
    const r = works(await run(`http://127.0.0.1:${port}`, own, 'board', 'add', 'Garden'), expect)
    const post = at('https').filter((x) => x.method === 'POST')
    expect(post.length === 1 && String(post[0].body).includes('Garden'), 'the change got lost')
    return r
  })
}
const first = await sends(308, up)
await test('only the first request goes to the old address', async (expect) => {
  const r = works(await run(`http://127.0.0.1:${first}`, own, 'status'), expect)
  expect(at('redirect').length === 1 && at('https').length === 2, 'the key went there again')
  return r
})
await test('watch after a redirect', async (expect) => { const r = works(await run(`http://127.0.0.1:${first}`, own, 'watch', '--once', '--json'), expect); expect(r.out.includes('"seq":7'), 'no event'); return r })
const big = join(tmp, 'big.bin'), content = Buffer.alloc(6 << 20, 'boardie!')
writeFileSync(big, content)
for (const early of [false, true]) {
  const port = await sends(308, up, { early })
  await test(`a file after a redirect${early ? ' that comes before all of it was sent' : ''}`, async (expect) => {
    const r = works(await run(`http://127.0.0.1:${port}`, own, 'file', 'add', '0190a000-0000-7000-8000-000000000009', big), expect)
    const post = at('https').find((x) => x.method === 'POST')
    expect(post?.body.includes(content), 'the file is not whole')
    for (const x of seen) delete x.body
    return r
  })
}
await test('a redirect on the same address', async (expect) => {
  const port = await sends(302, (p) => p.startsWith('/there') ? up(p.slice(6)) : '/there' + p)
  return works(await run(`http://127.0.0.1:${port}`, own, 'board', 'list'), expect)
})
const refused = async (name, make, options) => test(`never to ${name}`, async (expect) => {
  const port = await sends(307, make, options)
  const r = await run(`${options?.tls ? 'https' : 'http'}://127.0.0.1:${port}`, own, 'board', 'list')
  expect(r.code === 1 && at('redirect').length === 1 && seen.length === 1, 'it went on')
  expect(r.err.includes('sends') && !r.err.includes(key), 'no clear message')
  return r
})
await refused('another host', (p) => `https://localhost:${secure}${p}`)
await refused('another port', (p) => `http://127.0.0.1:${other}${p}`)
await refused('http from https', (p) => `http://127.0.0.1:${plain}${p}`, { tls: true })
await refused('another host that starts the same', (p) => `https://127.0.0.1@localhost:${secure}${p}`)
await refused('something else than a web address', () => 'file:///etc/passwd')
await test('a redirect without an end', async (expect) => { const port = await sends(302, (p) => p); const r = await run(`http://127.0.0.1:${port}`, own, 'board', 'list'); expect(r.code === 1 && seen.length < 20, 'no end'); return r })

// Signing in through the browser. The tests take the place of the browser, so nothing opens.
await test('sign-in, while another connection says nothing', async (expect) => {
  const bin = join(tmp, 'bin')
  mkdirSync(bin)
  for (const name of ['open', 'xdg-open']) writeFileSync(join(bin, name), '#!/bin/sh\n', { mode: 0o755 })
  const port = await listen(http.createServer((q, r) => answer(r, 201, { client_id: 'app' })))
  const child = spawn(program, ['login', `http://127.0.0.1:${port}`], { env: { PATH: `${bin}:${process.env.PATH}`, HOME: join(tmp, 'login') } })
  let out = '', silent
  const ended = new Promise((ok) => child.on('close', ok)), late = setTimeout(() => child.kill('SIGKILL'), 10_000)
  try {
    const ask = await new Promise((ok, no) => {
      const read = (d) => { out += d; const url = out.match(/http\S+authorize\S+(?=\s)/); if (url) ok(new URL(url[0]).searchParams) }
      child.stdout.on('data', read); child.stderr.on('data', read); child.on('close', () => no('it ended: ' + out))
    })
    const back = new URL(ask.get('redirect_uri'))
    silent = net.connect(back.port, '127.0.0.1').on('error', () => {})
    await new Promise((ok) => silent.on('connect', ok))
    const r = await fetch(`${back}?state=${ask.get('state')}`, { redirect: 'manual', signal: AbortSignal.timeout(8000) })
    expect(r.status === 303, `status ${r.status}`)
    expect(await ended === 4, 'not refused without a code')
  } finally { silent?.destroy(); child.kill('SIGKILL'); clearTimeout(late) }
  return { out }
})

// Errors
await test('a file that is not there', async (expect) => { const r = await run(`http://127.0.0.1:${plain}`, {}, 'file', 'add', '0190a000-0000-7000-8000-000000000009', 'nofile'); expect(r.code === 1 && r.err === "nofile can't be read: it doesn't exist.\n", 'no clear message'); return r })
await test('a server that is gone', async (expect) => { const r = await run('http://127.0.0.1:1', {}, 'board', 'list'); expect(r.code === 1 && r.err === "http://127.0.0.1:1 can't be reached: nothing answers there.\n", 'no clear message'); return r })

console.log(wrong ? `${wrong} of ${count} failed` : `All ${count} good.`)
process.exit(wrong ? 1 : 0)
