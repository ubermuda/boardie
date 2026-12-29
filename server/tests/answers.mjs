// Lets a server ask another one that gives broken answers, and checks that it goes on. Sign-in with a
// provider is what asks, because that may be on this computer.
//   node answers.mjs zig [rounds of random damage]
import { readdirSync, readFileSync } from 'node:fs'
import net from 'node:net'
import { setTimeout as sleep } from 'node:timers/promises'
import { start } from './lib.mjs'

const name = process.argv[2], rounds = Number(process.argv[3] ?? 400), port = 8480
const text = JSON.stringify({ issuer: `http://127.0.0.1:${port}`, authorization_endpoint: 'http://127.0.0.1:1/a', token_endpoint: 'http://127.0.0.1:1/t', jwks_uri: 'http://127.0.0.1:1/k' })
const http = (status, headers, body = '') => Buffer.concat([Buffer.from(`HTTP/1.1 ${status}\r\nContent-Type: application/json\r\n${headers}\r\n`, 'latin1'), Buffer.from(body, 'latin1')])
const pieces = 'Transfer-Encoding: chunked\r\n', long = text + 'x'.repeat(5000)
const plain = {
  'a piece of the largest size': http('200 OK', pieces, 'ffffffffffffffff\r\n' + long),
  'almost the largest': http('200 OK', pieces, 'fffffffffffffffe\r\n' + long),
  'a little less': http('200 OK', pieces, 'fffffffffffffffd\r\n' + long),
  'a long end': http('200 OK', pieces, `0\r\nA: ${'b'.repeat(200_000)}\r\n\r\n`),
  'a wrong end': http('200 OK', pieces, '3\r\nabcX\r\n'),
  'the largest length': http('200 OK', 'Content-Length: 18446744073709551615\r\n', long),
  'nothing, compressed': http('204 No Content', 'Content-Encoding: zstd\r\n', long),
  'nothing new, in pieces': http('304 Not Modified', pieces + 'Content-Encoding: gzip\r\n', 'ffffffffffffffff\r\n'),
  'something else first': http('103 Early Hints', 'Content-Encoding: compress\r\n' + pieces, 'ffffffffffffffff\r\n'),
  'elsewhere, in pieces': http('302 Found', pieces + 'Location: /b\r\n', 'ffffffffffffffff\r\n'),
  'elsewhere, but where': http('302 Found', 'Location: http://[::1%25a\x80]:99999/%zz\r\n'),
  'no status': http('zzz', '', long),
  'a large status': http('999', '', long),
  'no head': Buffer.from('\r\n\r\n'),
  'nothing at all': Buffer.alloc(0),
}

const u16 = (n) => [n >> 8 & 255, n & 255], u24 = (n) => [n >> 16 & 255, ...u16(n)]
const message = (type, body) => [type, ...u24(body.length), ...body]
const record = (body) => Buffer.from([22, 3, 3, ...u16(body.length), ...body])
/** What a server says first with TLS 1.2, where its certificate isn't encrypted. */
const tls = (...certificates) => {
  const all = certificates.flatMap((c) => [...u24(c.length), ...c])
  return Buffer.concat([record(message(2, [3, 3, ...Array(32).fill(7), 0, 0xc0, 0x2f, 0])), record(message(11, [...u24(all.length), ...all]))])
}
// From a real one, as far as what every certificate starts with.
const whole = [0x30, 0x82, 1, 0x0a, 0x30, 0x81, 0xb1, 0xa0, 3, 2, 1, 2, 2, 1, 1, 0x30, 0x0d, 6, 9, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 1, 1, 0x0b, 5, 0, 0x30, 0x0c, 0x31, 0x0a, 0x30, 8, 6, 3, 0x55, 4, 3, 0x0c, 1, 0x61, 0x30, 0x1e, 0x17, 0x0d, ...Buffer.from('260101000000Z'), 0x17, 0x0d, ...Buffer.from('360101000000Z')]
const encrypted = {
  'an empty certificate': tls([]),
  'one byte of a certificate': tls([0x30]),
  'a certificate of the largest size': tls([0x30, 0x84, 255, 255, 255, 255, 0x30, 0]),
  'half a certificate': tls(whole.slice(0, 20)),
  'most of a certificate': tls(whole),
  'no certificate': tls(),
  'nothing after hello': tls().subarray(0, 48),
}

let now, asked = 0, tries = 0, wrong = 0
const problem = (...x) => { wrong++; console.log('WRONG', ...x) }
const other = net.createServer((c) => {
  c.on('error', () => {}).once('data', () => { asked++; c.end(now) })
})
await new Promise((ok) => other.listen(port, '127.0.0.1', ok))

let s
const again = async (scheme) => {
  await s?.stop()
  s = await start(name, 8471, { empty: true, env: { BOARDIE_OIDC_ISSUER: `${scheme}://127.0.0.1:${port}`, BOARDIE_OIDC_CLIENT_ID: 'boardie' } })
}
const alive = () => s.send('GET', '/healthz').then((r) => r.status === 200, () => false)
/** The processes that a process has started, and that are still there. */
const children = () => readdirSync('/proc').filter((p) => /^\d+$/.test(p) && (() => { try { return readFileSync(`/proc/${p}/stat`, 'utf8').split(') ').pop().split(' ')[1] === String(s.pid) } catch { return false } })())
const ask = async (about, answer, scheme) => {
  now = answer
  // Somebody else each time, because nobody may try often.
  const from = `127.1.${(tries >> 8) + 1}.${tries++ % 254 + 1}`
  const before = asked, r = await s.send('POST', '/api/v1/oidc/start', {}, { from }).catch(() => null)
  if (asked === before) problem(about, 'the other server wasn’t asked')
  if (r && r.status >= 500) problem(about, r.status, r.text.slice(0, 200))
  if (r && await alive()) return r
  problem(about, 'the server is gone')
  console.log('   ', JSON.stringify(answer.toString('latin1').slice(0, 300)))
  await again(scheme)
}
const damaged = (b) => {
  const x = Buffer.from(b), at = () => Math.floor(Math.random() * Math.min(x.length, 400))
  for (let i = 0; i < 1 + Math.random() * 4; i++) x[at()] = Math.random() < 0.3 ? [0, 255, 128, 13, 10, 0x30][Math.floor(Math.random() * 6)] : Math.random() * 256
  return Math.random() < 0.2 ? x.subarray(0, at()) : x
}

for (const [scheme, all, good] of [['http', plain, http('200 OK', pieces, `${text.length.toString(16)}\r\n${text}\r\n0\r\n\r\n`)], ['https', encrypted]]) {
  await again(scheme)
  if (good) {
    const r = await ask('a good answer', good, scheme)
    if (!r?.json?.url?.startsWith('http://127.0.0.1:1/a?')) problem('a good answer isn’t understood', r?.status, r?.text)
  }
  for (const [about, answer] of Object.entries(all)) await ask(about, answer, scheme)
  const from = [...Object.values(all).filter((b) => b.length > 0), ...(good ? [good, good, good] : [tls(whole), tls(whole), tls(whole, whole)])]
  for (let i = 0; i < rounds; i++) await ask('damaged', damaged(from[i % from.length]), scheme)
  await sleep(100)
  if (children().length > 0) problem(children().length, 'processes are still there')
}
await s.stop()
other.close()
console.log(asked, 'answers,', wrong ? `${wrong} went wrong` : 'nothing went wrong')
process.exit(wrong ? 1 : 0)
