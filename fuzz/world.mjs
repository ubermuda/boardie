// What a round works on: a board of its own, and what is known about it.
import { Wrong } from './lib.mjs'

const singular = { boards: 'board', cards: 'card', lists: 'list', checklists: 'checklist', items: 'item', links: 'link', comments: 'comment', history: 'history', attachments: 'attachment', people: 'person', agents: 'agent', asks: 'ask' }

export class World {
  constructor(r, servers) {
    this.r = r
    this.servers = servers
    this.ids = { board: [], card: [], list: [], checklist: [], item: [], link: [], comment: [], history: [], attachment: [], person: [], agent: [], ask: [] }
    this.codes = []
  }

  add(kind, id) { if (kind && id && !this.ids[kind].includes(id) && !this.servers.first.keep.includes(id)) this.ids[kind].push(id) }

  async must(what, request) {
    const a = await this.servers.ask(what, request)
    if (a.status >= 300) throw new Wrong(`${what} answers ${a.status}: ${a.text}`)
    return a.json
  }

  /** Makes the board, with a few cards. */
  async begin(who = 'agent') {
    this.board = this.r.id()
    await this.must('create a board', { method: 'POST', path: '/api/v1/boards', who, body: { id: this.board, name: `Round ${this.board.slice(0, 8)}`, code: 'F' + this.board.replace(/\D/g, '').slice(0, 7), lists: ['To do', 'Doing', 'Done'] } })
    this.add('board', this.board)
    await this.learn()
    for (let i = 0; i < 3; i++) {
      const id = this.r.id()
      await this.must('create a card', { method: 'POST', path: `/api/v1/lists/${this.ids.list[i % this.ids.list.length]}/cards`, body: { id, title: `Card ${i}`, description: i ? 'one two\n\nthree' : '' } })
      this.add('card', id)
    }
    return this
  }

  /** Reads the board, and checks that it is in order. */
  async learn() {
    const a = await this.servers.ask('get a board', { path: `/api/v1/boards/${this.board}?include=descriptions,comments`, who: 'person' })
    if (a.status !== 200) return
    const v = a.json
    // A list and a card may have the same ID.
    for (const all of [v.lists, v.cards]) if (new Set(all.map((x) => x.id)).size !== all.length) throw new Wrong('the board has something twice')
    if (new Set(v.cards.map((c) => c.code)).size !== v.cards.length) throw new Wrong('two cards have the same code')
    for (const l of v.lists) this.add('list', l.id)
    for (const c of v.cards) {
      if (!v.lists.some((l) => l.id === c.listId)) throw new Wrong(`card ${c.code} is in a list that isn’t on the board`)
      this.add('card', c.id)
      if (!this.codes.includes(c.code)) this.codes.push(c.code)
    }
    for (const all of [v.lists, ...v.lists.map((l) => v.cards.filter((c) => c.listId === l.id))]) {
      const places = all.map((x) => x.position)
      if (places.some((p, i) => i && !(places[i - 1] < p))) throw new Wrong(`these places aren’t in order: ${places}`)
    }
    return v
  }

  /** Remembers what is new in the answer to a request. */
  see(path, a) {
    if (a.status >= 300 || !a.json || typeof a.json !== 'object') return
    const last = path.split('?')[0].split('/').filter((x) => singular[x]).pop()
    if (a.json.agent?.id) this.add('agent', a.json.agent.id)
    if (a.json.person?.id) this.add('person', a.json.person.id)
    for (const x of [a.json].flat()) if (typeof x?.id === 'string') this.add(singular[last], x.id)
    for (const [k, kind] of [['comments', 'comment'], ['checklists', 'checklist'], ['attachments', 'attachment'], ['items', 'item'], ['links', 'link'], ['history', 'history']]) for (const x of Array.isArray(a.json[k]) ? a.json[k] : []) this.add(kind, x.id)
  }

  /** The ID of something here, also written in other ways that mean the same, or the code of a card. */
  ref(kind) {
    const r = this.r
    if (r.chance(4)) return r.pick([r.id(), '', 'x', '00000000-0000-0000-0000-000000000000', 'NOPE', 'NOPE-1', 'a-0', '-', "'", '\u0131', 'é', '%', '../x', 'F1-99999999999999999999'])
    if (kind === 'card' && this.codes.length && r.chance(30)) { const c = r.pick(this.codes); return r.chance(20) ? c.toLowerCase() : c }
    const id = r.pick(this.ids[kind]?.length ? this.ids[kind] : [r.id()])
    // Only the ones that were chosen here are the same on every server.
    return id[14] === '4' && r.chance(8) ? r.pick([id.toUpperCase(), id.replaceAll('-', ''), 'urn:uuid:' + id, `{${id}}`, ` ${id}`, id + '0', id.slice(0, -1)]) : id
  }

  async end(same = true) {
    if (same) await this.learn()
    await this.servers.ask('archive a board', { method: 'POST', path: `/api/v1/boards/${this.board}/archive`, who: 'person', same })
    await this.servers.ask('delete a board', { method: 'DELETE', path: `/api/v1/boards/${this.board}`, who: 'person', same })
  }
}
