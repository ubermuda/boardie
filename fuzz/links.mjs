// Opens addresses that don't exist or are damaged, and tries to send people to another site.
import { addresses, text } from './random.mjs'
import { Wrong } from './lib.mjs'
import { World } from './world.mjs'

const pages = ['/', '/b/', '/join/', '/for-you', '/archive', '/settings', '/settings/', '/setup', '/sign-in', '/reset', '/approve', '/assets/', '/api', '/api/', '/api/v1/', '/agents.md', '/icon.svg', '/manifest.json', '/licenses.txt', '/oauth/', '/.well-known/', '/mcp', '/healthz', '//', '/%2e%2e/', '/assets/../']
const pieces = ['..', '.', '%2e%2e', '%2f', '%5c', '\\', '//', '%00', '%0d%0aX-Bad: 1', '%', '%zz', '%ff', '%e2%80%ae', ';', ':', '@', '?', '#', '??', '&', '=', '+', '%20', "'", '"', '<', 'index.html', 'dist', 'x'.repeat(3000), '-1', '-0', '-00001', '-999999999', '-9999999999999999999']
const secret = 'Only for members'

export async function round(r, servers) {
  const w = await new World(r, servers).begin()
  await w.must('name the board', { method: 'PATCH', path: `/api/v1/boards/${w.board}`, body: { name: secret } })
  await w.learn()
  const codes = [...w.codes, ...w.codes.map((c) => c.split('-')[0])]
  for (let i = 0; i < 40; i++) {
    const path = (r.chance(50) ? '/b/' + r.pick(codes) : r.pick(pages)) + r.list(3, () => r.pick(pieces)).join(r.pick(['', '/']))
    const clean = path.replace(/[^\x21-\x7e]/g, '')
    const who = r.pick(['person', 'nobody'])
    const a = await servers.ask('open an address', { path: clean, who, same: false })
    if (a.headers['x-bad']) throw new Wrong('an address adds a header')
    if (who === 'nobody' && a.text?.includes(secret)) throw new Wrong('somebody who isn’t signed in sees the name of a board')
    here(a, clean)
    if (/^text\/html/.test(a.headers['content-type']) && a.text.includes('id="boot"')) JSON.parse(/id="boot">([^<]*)<\/script>/.exec(a.text)[1])
  }
  for (let i = 0; i < 8; i++) await approve(r, servers)
  for (let i = 0; i < 8; i++) await trade(r, servers)
  await w.end()
}

/** Pages only send people to another page here. */
function here(a, from) {
  const to = a.headers.location
  if (!to) return
  const base = 'http://boardie.test'
  if (!URL.canParse(to, base) || new URL(to, base).origin !== base && !/^http:\/\/localhost:\d+$/.test(new URL(to, base).origin)) throw new Wrong(`${from} leads to ${to}`)
}

const forbidden = /^(javascript|data|vbscript|blob|file|filesystem|about|view-source|ws|wss|ftp|chrome|intent):$/

/** A program introduces itself with an address, and asks for access. The browser goes there afterwards. */
async function approve(r, servers) {
  const uri = r.weighted([[5, () => r.pick(addresses)], [2, () => r.pick(addresses) + r.pick(['#', '?a=b', '@evil.com', '\\', '%0d%0a', ' '])], [1, () => text(r)]])()
  // The Zig server refuses addresses with a # or with letters outside ASCII, and Go only when they are used.
  const a = await servers.ask('introduce a program', { method: 'POST', path: '/oauth/register', who: 'nobody', same: URL.canParse(uri) && /^[\x21-\x7e]+$/.test(uri) && !/[#\\]/.test(uri), body: { client_name: text(r), redirect_uris: [uri] } })
  if (a.status !== 201) return
  // What a browser makes of the address counts, and not what the server does.
  if (!URL.canParse(uri)) return
  const to = new URL(uri)
  if (forbidden.test(to.protocol)) throw new Wrong(`a program may send people to ${JSON.stringify(uri)}`)
  if (to.protocol === 'http:' && !/^(localhost|127\.[\d.]+|\[::1\])$/.test(to.hostname)) throw new Wrong(`a program may send people to ${JSON.stringify(uri)}, which isn’t encrypted`)
  if (/^https?:$/.test(to.protocol) && (to.username || to.password)) throw new Wrong(`a program may send people to ${JSON.stringify(uri)}, which hides where that is`)
  const other = r.chance(40) ? r.pick(addresses) : uri
  const ask = new URLSearchParams({ client_id: a.json.client_id, redirect_uri: other.toWellFormed(), response_type: r.pick(['code', 'code', 'token', '']), state: text(r).toWellFormed().slice(0, 500), code_challenge: 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM', code_challenge_method: r.pick(['S256', 'S256', 'plain']), scope: r.pick(['', 'read', 'read write']) })
  const b = await servers.ask('ask for access', { path: '/oauth/authorize?' + ask, who: 'person', same: false })
  const next = b.headers.location
  if (!next) throw new Wrong(`asking for access answers ${b.status} and leads nowhere`)
  if (next.startsWith('/approve?')) {
    const id = new URL(next, 'http://x').searchParams.get('request')
    const v = await servers.ask('see who asks', { path: '/api/v1/approvals/' + id, who: 'person', same: false })
    if (v.status === 200 && /[\r\n]/.test(v.json.name)) throw new Wrong('the name of a program has more than one line')
    return
  }
  const gone = new URL(next)
  if (gone.protocol !== to.protocol || gone.host !== to.host) throw new Wrong(`a program that is at ${JSON.stringify(uri)} sends people to ${next}`)
}

/** Values that a program sends to get in, all of them wrong. */
async function trade(r, servers) {
  const odd = () => r.pick([() => text(r).toWellFormed(), () => r.pick(pieces), () => 'kb_' + r.pick(pieces) + '.' + r.pick(pieces)])()
  const form = { grant_type: r.pick(['authorization_code', 'refresh_token', odd()]), client_id: odd(), code: odd(), refresh_token: odd(), token: odd(), redirect_uri: odd(), code_verifier: odd() }
  // Pieces such as %00 and %ff stay as they are.
  const body = Object.entries(form).map(([k, v]) => `${k}=${/%[0-9a-f]{2}/.test(v) && r.chance(70) ? v.replace(/[&+ ]/g, '') : encodeURIComponent(v)}`).join('&')
  const a = await servers.ask('trade a code', { method: 'POST', path: r.pick(['/oauth/token', '/oauth/token', '/oauth/revoke']), who: 'nobody', same: false, body, headers: { 'Content-Type': 'application/x-www-form-urlencoded' } })
  if (a.json?.access_token) throw new Wrong('a program gets in with made up values')
  const b = await servers.ask('sign in', { method: 'POST', path: '/api/v1/session', who: 'nobody', same: false, body: { email: odd(), password: odd() } })
  if (b.status < 300) throw new Wrong('somebody gets in with made up values')
}
