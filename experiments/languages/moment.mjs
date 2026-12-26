// Somebody who only picked a name connects agents while that person adds their first password. None of
// those agents may keep working afterwards. node moment.mjs <program>
import { setTimeout as sleep } from 'node:timers/promises'
import { start } from './lib.mjs'

const name = process.argv[2]
const s = await start(name, 8260, { empty: true })

/** A browser with cookies and an address of its own. */
function browser(from) {
  const cookies = new Map()
  return async (method, path, body) => {
    const r = await s.send(method, '/api/v1' + path, body, { from, headers: { Cookie: [...cookies].map((c) => c.join('=')).join('; ') } })
    for (const c of r.headers['set-cookie'] ?? []) cookies.set(...c.split(';')[0].split(/=(.*)/s, 2))
    return r
  }
}

await browser('127.0.0.1')('POST', '/setup/skip')
const seen = { connected: 0, refused: 0, 'still working': 0 }
for (let i = 1; i <= 40; i++) {
  const own = browser('127.0.1.' + i), other = browser('127.0.2.' + i)
  await own('POST', '/people', { name: 'Person ' + i })
  const { person } = (await own('GET', '/session')).json
  await other('POST', `/people/${person.id}/pick`, {})
  let on = true
  const agents = Promise.all(Array.from({ length: 8 }, async (_, k) => {
    for (let n = 0; on; n++) {
      const { status } = await other('POST', '/agents', { name: `Agent ${k} ${n}` })
      if (status < 300) seen.connected++
      if (status === 401) seen.refused++
    }
  }))
  const r = await own('PUT', '/password', { email: `person${i}@example.com`, password: 'long enough for this' })
  if (r.status !== 204) throw new Error(r.text)
  await sleep(10)
  on = false
  await agents
  seen['still working'] += (await own('GET', '/agents')).json.filter((g) => !g.paused).length
}
await s.stop()
console.log(name, seen)
if (seen['still working'] || !seen.connected || !seen.refused) process.exit(1)
