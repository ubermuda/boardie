// Sends requests that no program would send, over a raw connection, and checks that the server
// refuses them, keeps answering, and doesn't use up its memory.
//   node broken.mjs zig [rounds of random damage]
// DATABASE is the address of a PostgreSQL database with a copy of seed/boardie.db, to use that instead.
import { readFileSync } from 'node:fs'
import net from 'node:net'
import { setTimeout as sleep } from 'node:timers/promises'
import { known, start } from './lib.mjs'

const name = process.argv[2], rounds = Number(process.argv[3] ?? 3000), k = known()
const s = await start(name, 8470, { env: { BOARDIE_REQUESTS_PER_MINUTE: '100000000', ...(process.env.DATABASE && { BOARDIE_DATABASE_URL: process.env.DATABASE }) } })
s.key = k.key
let wrong = 0
const problem = (...x) => { wrong++; console.log('WRONG', ...x) }
const memory = () => Math.round(Number(/VmRSS:\s+(\d+)/.exec(readFileSync(`/proc/${s.pid}/status`, 'utf8'))[1]) / 1024)
const alive = () => s.send('GET', '/api/v1/boards/' + k.boards[50].id).then((r) => r.status === 200, () => false)

// Somebody else, who has to get through whatever the others do.
const cookie = async (path, body, was) => {
  const r = await s.send('POST', '/api/v1' + path, body, { headers: { Authorization: '', ...(was && { Cookie: was }) } })
  return { ...r, cookie: r.headers['set-cookie']?.map((x) => x.split(';')[0]).join('; ') }
}
const sam = await cookie('/session', { email: 'sam@example.com', password: 'correct horse battery' })
const invite = await cookie('/invites', { name: 'Kim ' + Date.now() }, sam.cookie)
if (!invite.json?.url) problem('nobody could be invited', sam.status, sam.text, invite.status, invite.text)
const kim = await cookie(`/invites/${invite.json.url.split('/').pop()}/join`, { name: 'Kim ' + Date.now(), color: 'green', email: `kim${Date.now()}@example.com`, password: 'another good password' })
if (!kim.cookie) problem('nobody else could join', kim.status, kim.text)

/** Sends bytes, and returns everything that comes back until the server is done, or quiet for a while. */
const raw = (sent, quiet = 1000, leave = false) => new Promise((ok) => {
  const c = net.connect(s.port, '127.0.0.1'), got = []
  const done = () => { c.destroy(); ok(Buffer.concat(got).toString('latin1')) }
  c.setTimeout(quiet, done)
  c.on('data', (d) => got.push(d)).on('error', done).on('close', done)
  c.write(sent, 'latin1')
  if (leave) c.end()
})
const statuses = (text) => [...text.matchAll(/HTTP\/1\.1 (\d+)/g)].map((m) => Number(m[1]))

const H = 'Host: localhost:8470\r\n', key = `Authorization: Bearer ${k.key}\r\n`, json = 'Content-Type: application/json\r\n'
const mcp = `POST /mcp HTTP/1.1\r\n${H}${key}${json}Accept: application/json, text/event-stream\r\n`
const chunked = 'Transfer-Encoding: chunked\r\n'
const post = `POST /api/v1/session HTTP/1.1\r\n${H}${json}`
const card = `POST /api/v1/lists/${k.boards[50].lists[0]}/cards HTTP/1.1\r\n${H}${key}${json}`
const sized = (head, body) => `${head}Content-Length: ${body.length}\r\n\r\n${body}`
const form = (body) => sized(`POST /api/v1/cards/${k.boards[50].cards[0]}/attachments HTTP/1.1\r\n${H}${key}Content-Type: multipart/form-data; boundary=x\r\n`, body)

// What is sent, and the status of each answer. Nothing means that the connection just ends.
const cases = {
  'no path': ['GET  HTTP/1.1\r\nHost: x\r\n\r\n', 400],
  'only a question mark': ['GET ? HTTP/1.1\r\nHost: x\r\n\r\n', 400],
  'a path without a slash': [`GET api HTTP/1.1\r\n${H}\r\n`, 400],
  'a whole address': [`GET http://localhost/healthz HTTP/1.1\r\n${H}\r\n`, 400],
  'a star': [`OPTIONS * HTTP/1.1\r\n${H}\r\n`, 400],
  'two slashes': [`GET // HTTP/1.1\r\n${H}\r\n`, 404],
  'no host': ['GET /healthz HTTP/1.1\r\n\r\n', 400],
  'two hosts': [`GET /healthz HTTP/1.1\r\n${H}Host: evil.example\r\n\r\n`, 400],
  'an odd host': ['GET /api/v1/session HTTP/1.1\r\nHost: [\r\n\r\n', 200],
  // Whoever looks at requests on their way, such as a proxy with rules, expects a text where one belongs.
  'numbers for a title': [sized(card, '{"title":[104,116,116,112]}'), 422],
  'numbers for a name in a list': [sized(`POST /api/v1/boards HTTP/1.1\r\n${H}${key}${json}`, '{"name":"A","lists":[[104]]}'), 422],
  'a number as text': [sized(`PATCH /api/v1/lists/${k.boards[50].lists[0]} HTTP/1.1\r\n${H}${key}${json}`, '{"cardLimit":"5"}'), 422],
  'numbers for an email address': [sized(post, '{"email":[97],"password":"b"}'), 422],
  'numbers for the name of a program': [sized(`POST /oauth/register HTTP/1.1\r\n${H}${json}`, '{"client_name":[104],"redirect_uris":["http://localhost/a"]}'), 400],
  'numbers for the address of a program': [sized(`POST /oauth/register HTTP/1.1\r\n${H}${json}`, '{"client_name":"a","redirect_uris":[[104]]}'), 400],
  'numbers for a method': [sized(mcp, '{"jsonrpc":"2.0","id":1,"method":[112,105,110,103]}'), 400],
  'no path in the API': [`GET /api/v1 HTTP/1.1\r\n${H}\r\n`, 404],
  'a line without a colon': [`GET /healthz HTTP/1.1\r\nabc\r\n\r\n`, 400],
  'a header that ends early': ['GET /healthz HTTP/1.1\r\nA: b\n\r\n', undefined],
  'only new lines': ['GET /healthz HTTP/1.1\n\n', undefined],
  'a space in the name of a header': [`GET /healthz HTTP/1.1\r\nA b: c\r\n\r\n`, 400],
  'a length with a plus': [`${post}Content-Length: +2\r\n\r\n{}`, 400],
  'a length with a line in it': [`${post}Content-Length: 1_0\r\n\r\n{"a":"b"}.`, 400],
  'a length below zero': [`${post}Content-Length: -1\r\n\r\n`, undefined],
  'the largest length': [`${post}Content-Length: 18446744073709551615\r\n\r\n`, 413],
  'the largest length for an agent': [`${mcp}Content-Length: 18446744073709551615\r\n\r\n`, 413],
  'the largest length for a file': [form('').replace('Content-Length: 0', 'Content-Length: 18446744073709551615'), 413],
  'the largest length for a page': [`GET /healthz HTTP/1.1\r\n${H}Content-Length: 18446744073709551615\r\n\r\n`, 200],
  'a length and pieces': [`${post}Content-Length: 2\r\n${chunked}\r\n0\r\n\r\n`, 400],
  'two lengths': [`${post}Content-Length: 2\r\nContent-Length: 2\r\n\r\n{}`, undefined],
  'something with HEAD': [`HEAD / HTTP/1.1\r\n${H}Content-Length: 5\r\n\r\nhello`, 200],
  'something with GET, and another request': [`GET /healthz HTTP/1.1\r\n${H}Content-Length: 5\r\n\r\nhelloGET /healthz HTTP/1.1\r\n${H}\r\n`, 200, 200],
  'two requests at once': [`GET /healthz HTTP/1.1\r\n${H}\r\nGET /healthz HTTP/1.1\r\n${H}\r\n`, 200, 200],
  'an expectation that means nothing': [`${post}Expect: gold\r\nContent-Length: 2\r\n\r\n{}`, undefined],
  'pieces': [`${card}${chunked}\r\n8\r\n{"title"\r\n5;x=y\r\n:"a"}\r\n0\r\nAfter: all\r\n\r\nGET /healthz HTTP/1.1\r\n${H}\r\n`, 200, 200],
  ...Object.fromEntries(['ffffffffffffffff', 'fffffffffffffffe', 'fffffffffffffffd', '10000000000000000', '7fffffffffffffff', '-1', '+2', '0x2', '', ' '].flatMap((size) => [
    [`a piece of "${size}" when signing in`, [`${post}${chunked}\r\n${size}\r\nab`, 400]],
    [`a piece of "${size}" for an agent`, [`${mcp}${chunked}\r\n${size}\r\nab`, 400]],
    [`a second piece of "${size}"`, [`${mcp}${chunked}\r\n2\r\nab\r\n${size}\r\nab`, 400]],
    [`a piece of "${size}" that nobody reads`, [`GET /healthz HTTP/1.1\r\n${H}${chunked}\r\n${size}\r\nab`, 200]],
    [`a piece of "${size}" without a key`, [`POST /mcp HTTP/1.1\r\n${H}${json}${chunked}\r\n${size}\r\nab`, 401]],
  ])),
  'a piece of the largest size for a file': [form('').replace('Content-Length: 0', 'Transfer-Encoding: chunked') + 'ffffffffffffffff\r\nab', undefined],
  'a piece of the largest size while following': [`GET /api/v1/events HTTP/1.1\r\n${H}${chunked}\r\nffffffffffffffff\r\nab`, 401],
  'more than somebody unknown may send': [sized(post, ' '.repeat(70_000)), 413],
  'more than that, in pieces': [`${post}${chunked}\r\n11170\r\n${' '.repeat(70_000)}\r\n0\r\n\r\n`, 413],
  'more than a session that ended may send': [sized(`${post}Cookie: boardie=nothing\r\n`, ' '.repeat(70_000)), 401],
  'a large description': [sized(card, JSON.stringify({ title: 'Large', description: 'a'.repeat(90_000) })), 200],
  'a large description in pieces': [`${card}${chunked}\r\n15f90\r\n${' '.repeat(90_000)}\r\ne\r\n{"title":"a"} \r\n0\r\n\r\n`, 200],
  'more than anybody may send': [sized(card, ' '.repeat((1 << 20) + 1)), 413],
  'lists in lists': [sized(card, '['.repeat(500_000)), 413],
  'lists in lists, not signed in': [sized(post, '['.repeat(60_000)), 413],
  'lists in lists, when an app introduces itself': [sized(`POST /oauth/register HTTP/1.1\r\n${H}${json}`, '{"redirect_uris":' + '['.repeat(16_000)), 400],
  'lists in lists, over MCP': [sized(mcp, '{"jsonrpc":"2.0","id":1,"method":"ping","params":{"a":' + '['.repeat(4_000_000)), 413],
  'a great many lines, over MCP': [sized(mcp, '{"jsonrpc":"2.0","id":1,"method":"ping","params":{"a":"' + 'a line\\n'.repeat(60_000) + '"}}'), 200],
  'a great many values, over MCP': [sized(mcp, '{"jsonrpc":"2.0","id":1,"method":"ping","params":{"a":[' + '0,'.repeat(2_000_000) + '0]}}'), 413],
  'a large message': [sized(mcp, '{"jsonrpc":"2.0","id":1,"method":"ping","params":{"a":"' + 'a'.repeat(4_000_000) + '"}}'), 200],
  'a message that is too large': [sized(mcp, '{"jsonrpc":"2.0","id":1,"method":"ping","params":{"a":"' + 'a'.repeat(36_000_000) + '"}}'), 413],
  'a form with nothing in it': [form('--x--\r\n'), 422],
  'a form with a great many parts': [form('--x\r\nContent-Disposition: form-data; name="a"\r\n\r\nb\r\n'.repeat(5000) + '--x--\r\n'), 422],
  'a form with a great many headers': [form('--x\r\n' + 'A: b\r\n'.repeat(5000) + '\r\nb\r\n--x--\r\n'), 422],
  'a form that ends early': [form('--x\r\nContent-Disposition: form-data; name="file"; filename="\\'), 422],
  'as many headers as fit': [`GET /healthz HTTP/1.1\r\n${H}${'Via: a\r\n'.repeat(1900)}\r\n`, 200],
  'more headers than fit': [`GET /healthz HTTP/1.1\r\n${H}${'Via: a\r\n'.repeat(3000)}\r\n`, undefined],
  'a time long ago': [`GET /api/v1/archive?before=0001-01-01T00:00:00Z HTTP/1.1\r\n${H}${key}\r\n`, 200],
  'numbers that are too large': [`GET /api/v1/boards/${k.boards[50].id}/activity?after=99999999999999999999&before=-9223372036854775808 HTTP/1.1\r\n${H}${key}\r\n`, 422],
  'half of a character': [`GET /api/v1/boards/a%e2 HTTP/1.1\r\n${H}${key}\r\n`, 422],
  'half of an escaped letter': [`GET /api/v1/cards?text=%&board=%f%zz%00 HTTP/1.1\r\n${H}${key}\r\n`, undefined, 'any'],
}

// Each case has its own socket and quiet period. Keep the health check after each.
const pending = Object.entries(cases)
async function checkCases() {
  while (pending.length) {
    const [about, [sent, ...want]] = pending.shift()
    const got = statuses(await raw(sent))
    if (!want.includes('any') && got.join() !== want.filter(Boolean).join()) problem(about + ': expected', want.join() || 'nothing', 'and got', got.join() || 'nothing')
    if (!await alive()) { problem(about + ': the server is gone'); process.exit(1) }
  }
}
await Promise.all(Array.from({ length: 8 }, checkCases))
// The same, but whoever sends it stops at any place.
let halves = 0
for (const [sent] of Object.values(cases)) if (sent.length < 2000) {
  await Promise.all(Array.from({ length: Math.ceil(sent.length / 7) }, (_, i) => (halves++, raw(sent.slice(0, i * 7), 1000, true))))
  if (!await alive()) { problem('the server is gone after some of', JSON.stringify(sent)); process.exit(1) }
}
console.log(Object.keys(cases).length, 'requests that no program would send, and', halves, 'that end early,', memory(), 'MB')

// Requests with random damage. The same for each run, so that what goes wrong can be repeated.
let seed = 1
const random = (n) => { seed = (seed * 48271) % 2147483647; return seed % n }
const B = k.boards[50], C = B.cards[1], text = 'Naïve **bold** _it_ [link](https://x.y "t")\\n- [ ] one\\n```\\nfence\\n```'
const call = (method, path, body = '') => sized(`${method} ${path} HTTP/1.1\r\n${H}${key}${json}Accept: */*\r\n`, body)
const tool = (name, body) => call('POST', '/mcp', `{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"${name}","arguments":${body}}}`)
const good = [
  ...Object.values(cases).map(([x]) => x).filter((x) => x.length < 20_000),
  call('GET', '/api/v1/events'), call('GET', '/api/v1/events?after=1&board=' + B.id), call('GET', '/'), call('GET', '/b/' + B.codes[3]), call('GET', '/assets/nothing.js'), call('GET', '/api/v1/session'), call('GET', '/agents.md'),
  call('GET', `/api/v1/boards/${B.code}?include=descriptions,comments&list=Done`), call('GET', '/api/v1/cards?text=normal+card%20x&board=' + B.code), call('GET', `/api/v1/boards/${B.id}/activity?after=1&before=900`), call('GET', '/api/v1/archive?before=2026-12-26T10:00:00.5+01:00'),
  call('PATCH', '/api/v1/cards/' + C, `{"title":"New","description":"${text}"}`), call('PATCH', '/api/v1/cards/' + C, '{"replace":[{"old":"one","new":"two"}]}'), call('POST', `/api/v1/cards/${C}/move`, `{"listId":"Done","after":"${B.codes[5]}"}`),
  call('PATCH', '/api/v1/cards', `{"cards":[{"cardId":"${B.codes[1]}","comment":"Said"},{"cardId":"${B.cards[2]}","first":true}]}`), call('POST', `/api/v1/boards/${B.id}/lists`, '{"name":"A","color":"sky","cardLimit":3}'), call('POST', '/api/v1/boards', '{"name":"Ünder Way 2"}'),
  call('POST', '/oauth/register', '{"client_name":"a","redirect_uris":["http://127.0.0.1:1/x"]}'), call('GET', '/oauth/authorize?client_id=app_x&redirect_uri=http://127.0.0.1/&code_challenge=a&state=%0d%0a'), call('GET', '/.well-known/oauth-authorization-server'),
  tool('get_board', `{"boardId":"${B.code}"}`), tool('update_card', `{"cardId":"${B.codes[2]}","title":"x","description":"${text}"}`), tool('find_cards', '{"text":"a"}'),
  form(`--x\r\nContent-Disposition: form-data; name="file"; filename="a\\"b.png"\r\n\r\n\x89PNG\r\n\x1a\n\r\n--x--\r\n`),
]
const odd = ['', ' ', '\r\n', '\n', '\r', '\0', ':', ';', ',', '/', '?', '%', '"', '\\', '[', ']', '{', '}', '\xff', '\xf0\x9f', '0', '-1', '18446744073709551616', 'chunked', 'ffffffffffffffff']
const damaged = () => {
  let x = good[random(good.length)]
  for (let i = random(4) + 1; i > 0; i--) {
    const at = random(x.length + 1), to = at + random(random(2) ? 4 : 40)
    x = x.slice(0, at) + (random(3) ? odd[random(odd.length)] : good[random(good.length)].slice(0, random(200))) + x.slice(random(2) ? at : to)
  }
  return x
}
for (let i = 0; i < rounds; i += 50) {
  const all = Array.from({ length: 50 }, damaged)
  await Promise.all(all.map((x) => raw(x, 100)))
  if (!await alive()) {
    problem('the server is gone after requests with random damage', i, 'to', i + 50)
    if (process.env.LOG) for (const x of all) console.log(JSON.stringify(x))
    process.exit(1)
  }
}
console.log(rounds, 'requests with random damage,', memory(), 'MB')

const as = `${H}Cookie: ${kim.cookie}\r\nConnection: close\r\n`
// With a new connection each time.
const visits = [
  [`GET / HTTP/1.1\r\n${H}Connection: close\r\n\r\n`, 200],
  // Each time with another address, because wrong passwords are counted for each.
  [() => sized(`POST /api/v1/session HTTP/1.1\r\n${H}${json}Connection: close\r\n`, `{"email":"kim${Math.random()}@example.com","password":""}`), 'any'],
  [`GET /api/v1/boards HTTP/1.1\r\n${as}\r\n`, 200],
  [sized(`POST /api/v1/boards HTTP/1.1\r\n${as}${json}`, JSON.stringify({ name: 'Mine', description: 'a'.repeat(90_000) })), 'any'],
]
const gone = [503, undefined]

// Many who start something and never finish it, and come back when they are sent away.
const crowd = async (about, n, sent, most, reads = true) => {
  // Thousands of sockets send the same bytes. Encode once, including for reconnects.
  const bytes = Buffer.from(sent, 'latin1')
  const all = new Set()
  let over = false, back = 0
  const come = () => {
    if (over) return // A reconnect can still be scheduled when this crowd leaves.
    const c = net.connect(s.port, '127.0.0.1')
    all.add(c)
    c.on('error', () => {}).on('close', () => { all.delete(c); if (!over) { back++; setTimeout(come, 50) } })
    c.write(bytes)
    if (reads) c.resume()
  }
  for (let i = 0; i < n; i++) {
    come()
    if (i % 100 === 99) await sleep(20)
  }
  await sleep(1500)
  let slowest = 0, failed = 0
  // Start one of each kind together. Each still opens its own connection.
  for (let i = 0; i < 80; i += visits.length) {
    await Promise.all(visits.slice(0, 80 - i).map(async ([ask, want]) => {
      const began = Date.now()
      const [got] = statuses(await raw(typeof ask === 'string' ? ask : ask(), 5000))
      if (want === 'any' ? gone.includes(got) : got !== want) failed++
      slowest = Math.max(slowest, Date.now() - began)
    }))
  }
  if (failed) problem(`${about}: ${failed} of 80 visits by somebody else failed`)
  const now = memory()
  if (now > most) problem(`${about}: ${now} MB, and ${most} is the most it should be`)
  console.log(`${about}: ${n} connections, which came back ${back} times, ${now} MB. Others wait ${slowest} ms at most`)
  over = true
  for (const c of all) c.destroy()
  for (let i = 0; !await alive(); i++) if (i > 100) { problem(about + ': the server doesn’t answer any more'); process.exit(1) } else await sleep(100)
}
const most = 200, spaces = ' '.repeat(1_000_000)
const file = `POST /api/v1/cards/${k.boards[50].cards[0]}/attachments HTTP/1.1\r\n${H}${key}Content-Type: multipart/form-data; boundary=x\r\nContent-Length: 9000000\r\n\r\n--x\r\nContent-Disposition: form-data; name="file"; filename="a"\r\n\r\n`
await crowd('nothing', 1100, '', most)
await crowd('nothing, from a great many', 9000, '', most)
await crowd('half a request', 1100, `GET / HTTP/1.1\r\n${H}`, most)
await crowd('stalled when signing in', 1100, `${post}Content-Length: 1048576\r\n\r\n` + spaces, most)
await crowd('stalled with less', 1500, `${post}Content-Length: 65536\r\n\r\n` + ' '.repeat(65_000), most)
await crowd('stalled in pieces', 1500, `${post}${chunked}\r\n` + '1\r\na\r\n'.repeat(20_000), most)
await crowd('stalled before a piece ends', 1500, `${post}${chunked}\r\n${'a'.repeat(5000)}`, most)
await crowd('stalled in a large piece', 1500, `${post}${chunked}\r\n20000\r\nab`, most)
await crowd('stalled after the last piece', 1500, `${post}${chunked}\r\n0\r\nVia: ${'a'.repeat(4200)}`, most)
await crowd('stalled when told to go on', 1500, `${post}Expect: 100-continue\r\nContent-Length: 65536\r\n\r\n`, most)
await crowd('stalled with many headers', 1500, `${post}${'Via: a\r\n'.repeat(1900)}Content-Length: 65536\r\n\r\n` + ' '.repeat(65_000), most)
await crowd('stalled by an agent', 1100, `${mcp}Content-Length: 4000000\r\n\r\n` + ' '.repeat(3_900_000), 300)
await crowd('stalled by an agent, in pieces', 1100, `${mcp}${chunked}\r\n3d0900\r\n${spaces}`, 300)
await crowd('stalled files', 1100, file + spaces, 300)
await crowd('the source that nobody takes', 1500, `GET /source.tar.gz HTTP/1.1\r\n${H}\r\n`, most, false)
await crowd('a page that nobody takes', 1500, `GET /api/openapi.json HTTP/1.1\r\n${H}\r\n`.repeat(20), 300, false)
await crowd('a compressed page that nobody takes', 1500, `GET / HTTP/1.1\r\n${H}Accept-Encoding: gzip\r\n\r\n`.repeat(20), 300, false)
await crowd('the API reference that nobody takes', 1500, `GET /api HTTP/1.1\r\n${H}Accept-Encoding: gzip\r\n\r\n`.repeat(20), 300, false)
await crowd('a large board that nobody takes', 600, `GET /api/v1/boards/${k.boards[5000]?.id ?? k.boards[1000].id} HTTP/1.1\r\n${H}${key}\r\n`, 300, false)
const attached = new FormData()
attached.append('file', new Blob([Buffer.alloc(9_000_000, 'a')]), 'a.bin')
const added = await fetch(`http://127.0.0.1:${s.port}/api/v1/cards/${k.boards[50].cards[0]}/attachments`, { method: 'POST', body: attached, headers: { Authorization: 'Bearer ' + k.key } }).then((r) => r.json())
await crowd('a file that nobody takes', 1100, `GET /api/v1/attachments/${added.id}/file HTTP/1.1\r\n${H}${key}\r\n`, 300, false)
// They follow from some time ago, when there was a lot to tell.
for (let i = 0; i < 60; i++) await s.send('POST', `/api/v1/cards/${k.boards[50].cards[1]}/comments`, { text: 'a'.repeat(49_000) })
const seq = (await s.send('GET', '/api/v1/boards/' + k.boards[50].id)).json.seq
await crowd('much news that nobody takes', 1500, `GET /api/v1/events?after=${seq - 60} HTTP/1.1\r\n${H}${key}\r\n`, 300, false)

await s.stop()
console.log(wrong ? `${wrong} went wrong` : 'nothing went wrong')
process.exit(wrong ? 1 : 0)
