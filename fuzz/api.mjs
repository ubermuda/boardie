// Calls everything in the API and over MCP, in any order, with values that fit and that don't.
import { fits, damage } from './random.mjs'
import { Looser, Wrong } from './lib.mjs'
import { World } from './world.mjs'

// These would end the round for everybody: they take away access, or answer with what is new outside.
const left = new Set(['follow-events', 'follow-seats', 'sign-out', 'sign-in', 'create-account', 'skip-account', 'change-password', 'add-password', 'forgot-password', 'reset-password', 'update-sign-in-settings', 'start-oidc', 'unlink-oidc', 'check-for-updates', 'use-my-gravatar', 'add-yourself', 'pick-person', 'join', 'ask-owner', 'delete-me', 'attach-file', 'set-my-picture'])
const kinds = { boardId: 'board', cardId: 'card', listId: 'list', checklistId: 'checklist', itemId: 'item', linkId: 'link', commentId: 'comment', historyId: 'history', attachmentId: 'attachment', person: 'person' }

export async function round(r, servers) {
  const w = await new World(r, servers).begin()
  const calls = Object.entries(servers.api.paths).flatMap(([path, all]) => Object.entries(all).map(([method, o]) => ({ path, method: method.toUpperCase(), o }))).filter((c) => !left.has(c.o.operationId))
  const usual = calls.filter((c) => /\/(cards|lists|checklists|items|links|comments|history)/.test(c.path))
  const form = '--x\r\nContent-Disposition: form-data; name="id"\r\n\r\n' + r.id() + '\r\n--x\r\nContent-Disposition: form-data; name="file"; filename="a.txt"\r\n\r\nhi\r\n--x--\r\n'
  const file = `/api/v1/cards/${w.ids.card[0]}/attachments`
  w.see(file, await servers.ask('attach a file', { method: 'POST', path: file, body: Buffer.from(form), headers: { 'Content-Type': 'multipart/form-data; boundary=x' } }))
  // One of everything, so that every call can work.
  const card = `/api/v1/cards/${w.ids.card[1]}`
  const make = async (what, path, body, who, method = 'POST') => w.see(path, await servers.ask(what, { method, path, body, who }))
  await make('create a checklist', card + '/checklists', { id: r.id(), name: 'Steps' })
  await make('add an item', `/api/v1/checklists/${w.ids.checklist[0]}/items`, { id: r.id(), text: 'Step' })
  await make('add a link', card + '/links', { id: r.id(), url: 'https://example.com/' + r.id() })
  await make('comment', card + '/comments', { id: r.id(), text: 'Said' })
  await make('save a description', card, { description: 'Something else' }, 'agent', 'PATCH')
  await make('add an agent', '/api/v1/agents', { name: 'Agent ' + r.id() }, 'person')
  await make('invite somebody', '/api/v1/invites', { name: 'Kim ' + r.id().slice(0, 8) }, 'person')
  w.see(card, await servers.ask('get a card', { path: card }))
  for (let i = 0; i < 60; i++) {
    if (r.chance(25)) await tool(r, servers, w)
    else await call(r, servers, w, r.pick(r.chance(60) ? usual : calls))
    if (i % 15 === 14) {
      await w.learn()
      const one = r.pick(w.ids.card)
      for (const p of [`/api/v1/cards/${one}`, `/api/v1/cards/${one}/history`]) w.see(p, await servers.ask('get a card', { path: p }))
    }
  }
  await w.end()
}

const label = (r) => r.pick(['bug', 'Bug', 'milestone:beta', 'milestone: 1.0', 'Milestone:BETA', 'milestone', 'é:É', 'É:é', 'a:b:c', 'a:b+c', ':', ' x : ', '', 'n' + r.int(300)])

const view = (r) => r.pick(['Beta', 'beta', ' BETA ', 'My week', 'my-week', 'Été', 'é', '?!', '', 'v' + r.int(60)])

const known = (w, chosen, about) => (name, schema) => {
  const r = w.r
  if (name === 'id' && schema.format === 'uuid' || name === 'id' && about.new) { chosen.id = r.chance(90) ? r.id() : w.ref(r.pick(Object.keys(w.ids))); return chosen.id }
  if (name === 'id') return w.ref(r.pick(['card', 'list', 'board']))
  if (name === 'after' && schema.type !== 'integer') return w.ref(about.lists ? 'list' : 'card')
  if (name === 'listId' && r.chance(20)) return r.pick(['To do', 'doing', 'DONE'])
  if (kinds[name]) return w.ref(kinds[name])
  if (name === 'assignee') return r.pick(['me', 'ME', '', 'Robin', 'Nobody', w.ref('person')])
  if (about.view) {
    if (name === 'after') return view(r)
    if (name === 'people') return Array.from({ length: r.int(4) }, () => r.pick(['me', 'ME', 'nobody', 'Robin', '', w.ref('person'), w.ref('agent')]))
    if (name === 'due') return Array.from({ length: r.int(3) }, () => r.pick(['late', 'soon']))
    if (name === 'name') return view(r)
  }
  if (name === 'view') return view(r)
  if (name === 'today') return r.pick(['2027-01-15', '9999-12-31', '0001-01-01', '2027-02-30', '', 'x'])
  if (name === 'due') return r.pick(['2027-01-15', '2028-02-29', '2027-02-29', '', ' 9999-12-31 ', '0001-01-01', '2027-1-5', 'tomorrow'])
  if (name === 'cardFront') return r.pick(['-description checklist comments -attachments due', 'due -checklist -comments attachments  description', 'due', 'due due due due due', '--due', ''])
  if (/^(l|addL|removeL)abels$/.test(name)) return Array.from({ length: r.int(4) }, () => label(r))
  if (/^newName$|alue$/.test(name) || name === 'name' && about.label) return label(r).split(':').at(r.chance(50) ? 0 : -1)
  if (name === 'code') return r.pick(['ab', 'A1', 'TOOLONGCODE', '1A', ' x9 ', 'É2', 'ı1', 'F' + r.int(1e6)])
  if (name === 'list') return w.ref('list')
  if (name === 'old') return r.pick(['one', 'two', 'three', '\n\n', 'e'])
  if (name === 'url') return r.pick(['https://example.com/' + r.int(9), 'http://a', 'HTTPS://EXAMPLE.COM', 'https://é.example/ é?é#é', 'https://a:b@c', 'codex://threads/a-1', 'codex://threads/' + r.id(), 'codex://settings', 'javascript:alert(1)', '//a', 'https://', 'https://[::1', 'https://a/%zz', ' https://a/ '])
  if (name === 'text' && about.search) return r.pick(['card', 'one', 'É', 'TWO three', '%', '_', '\\', "'"])
}

async function call(r, servers, w, { path, method, o }) {
  const chosen = {}, about = { view: /-view$/.test(o.operationId), label: o.operationId === 'update-label', new: method === 'POST', lists: /lists/.test(o.operationId) || path.endsWith('/lists') || path.endsWith('/lists/{id}/move') }
  const parts = path.split('/')
  let at = parts.map((p, i) => {
    if (p[0] !== '{') return p
    if (p === '{view}') return encodeURIComponent(view(r)) || '%20'
    const kind = { boards: 'board', cards: 'card', lists: 'list', checklists: 'checklist', items: 'item', links: 'link', comments: 'comment', history: 'history', attachments: 'attachment', people: 'person', agents: 'agent', asks: 'ask' }[parts[i - 1]]
    return encodeURIComponent(w.ref(kind).toWellFormed()) || '%20'
  }).join('/')
  const values = { known: known(w, chosen, about), schemas: servers.api.components.schemas }
  const query = (o.parameters ?? []).filter((p) => p.in === 'query' && r.chance(60)).map((p) => {
    // How many events a server has had isn't the same on both.
    if (p.schema.type === 'integer') return `${p.name}=${r.pick(['0', '-1', '99999999999999999999', 'x', '1e3', '%2B5', '0x1'])}`
    let v = p.name === 'before' && p.schema.format === 'date-time' ? r.pick(['0002-01-01T00:00:00Z', '9999-12-31T23:59:59Z', '2099-01-01T00:00:00+02:00', '2099-01-01', 'x', '2099-02-30T00:00:00Z', '2099-01-01T00:00:00.123456789Z']) : fits(r, p.schema, { ...values, known: known(w, {}, { search: true }), name: p.name })
    if (Array.isArray(v)) v = v.join(',')
    return `${p.name}=${encodeURIComponent([...String(v).toWellFormed()].slice(0, 500).join(''))}`
  })
  if (query.length) at += '?' + query.join('&')
  const schema = o.requestBody?.content?.['application/json']?.schema
  let body = schema && fits(r, schema, { ...values, wrong: r.chance(80) ? 0 : 10 })
  if (body !== undefined && r.chance(4)) {
    body = r.pick([(b) => damage(r, Buffer.from(b), 1 + r.int(2)), (b) => Buffer.from('\ufeff' + b), (b) => Buffer.from(b + b), (b) => Buffer.from(b.replace('{', '{"id":1,')), () => Buffer.from('['.repeat(20_000)), () => Buffer.alloc(0)])(JSON.stringify(body))
  }
  const ok = Object.entries(o.responses).find(([s]) => s[0] === '2')?.[1].content?.['application/json']?.schema
  const who = r.weighted([[6, 'agent'], [6, 'person'], [1, 'nobody']])
  const a = await servers.ask(o.operationId, { method, path: at, body, who, answer: ok, headers: Buffer.isBuffer(body) ? { 'Content-Type': 'application/json' } : {} })
  if (who === 'nobody' && a.status < 300 && !/session|updates|invites/.test(path)) throw new Wrong(`somebody who isn’t signed in may ${o.operationId}`)
  w.see(path, a)
}

/** Lets an agent use one of its tools. */
async function tool(r, servers, w) {
  const t = r.pick(servers.tools), chosen = {}
  const args = fits(r, t.inputSchema, { known: known(w, chosen, { new: false, view: /_view$/.test(t.name), label: t.name === 'update_label', lists: /list/.test(t.name), search: t.name === 'find_cards' }), schemas: t.inputSchema.$defs ?? {}, wrong: r.chance(80) ? 0 : 8 })
  const a = await servers.ask(t.name, {
    method: 'POST', path: '/mcp', headers: { Accept: 'application/json, text/event-stream' }, kind: t.name, same: false,
    body: { jsonrpc: '2.0', id: 1, method: 'tools/call', params: { name: t.name, arguments: args } },
  })
  const answers = servers.answers.map(answered)
  const worked = answers.map((x) => !!x && !x.error && !x.result?.isError)
  // The MCP library of Go compares the arguments with their description first.
  const unfit = /validating \\"arguments|cannot unmarshal/.test(JSON.stringify(answers[0]))
  if (worked.some((x) => x !== worked[0])) throw new (unfit ? Looser : Wrong)(`the tool ${t.name} only works on one server:\n  ${answers.map((x) => JSON.stringify(x).slice(0, 300)).join('\n  ')}`)
  for (const x of answers) looksRight(t, a, x)
}

const answered = (a) => a.json ?? (a.text?.includes('data:') ? JSON.parse(/^data: ?(.*)$/m.exec(a.text)[1]) : undefined)

function looksRight(t, a, m) {
  if (!m || !('result' in m) && !('error' in m)) throw new Wrong(`the tool ${t.name} answers nothing: ${a.status} ${a.text?.slice(0, 200)}`)
  const said = JSON.stringify(m.error ?? (m.result?.isError ? m.result.content : ''))
  if (/Something went wrong|SQLSTATE|SQLITE|constraint failed|goroutine/i.test(said)) throw new Wrong(`the tool ${t.name} fails: ${said.slice(0, 300)}`)
}
