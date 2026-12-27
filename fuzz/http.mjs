// Sends damaged requests over raw connections. The server refuses them, and goes on.
import { damage } from './random.mjs'
import { Wrong, raw } from './lib.mjs'
import { World } from './world.mjs'

export async function round(r, servers) {
  const w = await new World(r, servers).begin()
  const make = (s) => {
    const as = `Host: localhost:${s.port}\r\nAuthorization: Bearer ${s.key}\r\n`, json = 'Content-Type: application/json\r\n'
    const sized = (head, body) => `${head}Content-Length: ${Buffer.byteLength(body)}\r\n\r\n${body}`
    return [
      `GET /healthz HTTP/1.1\r\n${as}\r\n`, `GET /b/${w.codes[0] ?? 'A'} HTTP/1.1\r\n${as}Accept-Encoding: gzip, br\r\n\r\n`,
      `GET /api/v1/events?after=0 HTTP/1.1\r\n${as}\r\n`, `GET /api/v1/boards/${w.board}?include=comments HTTP/1.1\r\n${as}If-None-Match: "x"\r\n\r\n`,
      sized(`PATCH /api/v1/cards/${w.ids.card[0]} HTTP/1.1\r\n${as}${json}`, '{"title":"Naïve","replace":[]}'),
      `POST /api/v1/cards/${w.ids.card[0]}/comments HTTP/1.1\r\n${as}${json}Transfer-Encoding: chunked\r\n\r\n8\r\n{"text":\r\n5;a=b\r\n"hi"}\r\n0\r\nAfter: all\r\n\r\n`,
      sized(`POST /mcp HTTP/1.1\r\n${as}${json}Accept: application/json, text/event-stream\r\n`, '{"jsonrpc":"2.0","id":1,"method":"tools/list"}'),
      sized(`POST /api/v1/cards/${w.ids.card[0]}/attachments HTTP/1.1\r\n${as}Expect: 100-continue\r\nContent-Type: multipart/form-data; boundary=x\r\n`, '--x\r\nContent-Disposition: form-data; name="file"; filename="a"\r\n\r\nhi\r\n--x--\r\n'),
      `GET / HTTP/1.1\r\n${as}Connection: Upgrade\r\nUpgrade: h2c\r\n\r\n`,
    ]
  }
  for (let i = 0; i < 4; i++) {
    const seeds = Array.from({ length: 40 }, () => [r.int(9), r.int(1e9)])
    await Promise.all(servers.all.flatMap((s) => {
      const good = make(s)
      return seeds.map(([which, seed]) => {
        const own = Object.assign(Object.create(Object.getPrototypeOf(r)), { a: seed })
        const bytes = damage(own, Buffer.from(good[which]), 1 + own.int(4))
        if (s === servers.first) servers.trace.push(`a connection: base64:${bytes.toString('base64')}`)
        servers.sent++
        return raw(s, bytes).then((got) => {
          const bad = /HTTP\/1\.1 (5\d\d)/.exec(got)
          // 501 and 505 are what HTTP has for what a server doesn't do.
          if (bad && !['501', '505'].includes(bad[1])) throw new Wrong(`${s.server} answers ${got.slice(0, 300)}\n  to ${JSON.stringify(bytes.toString('latin1'))}`)
        })
      })
    }))
    const a = await servers.ask('is it still there', { path: '/healthz', who: 'nobody' })
    if (a.status !== 200) throw new Wrong(`it answers ${a.status} afterwards`)
  }
  await w.end(false)
}
