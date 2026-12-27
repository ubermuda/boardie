// Saves text of every kind, and checks that the same comes back everywhere it shows.
import { markdown, text } from './random.mjs'
import { Wrong } from './lib.mjs'
import { World } from './world.mjs'

// What a server saves for a text with half a character in it: JSON can write one, UTF-8 can't.
const saved = (t) => t.toWellFormed()
const same = (what, got, want) => { if (got !== want) throw new Wrong(`${what} isn’t what was saved: ${JSON.stringify(got)?.slice(0, 300)}\n  and not ${JSON.stringify(want).slice(0, 300)}`) }
// Go also takes these from the ends of a text, and leaves a byte order mark.
const trim = (t) => t.replace(/^(?:(?!\ufeff)[\s\x85])+|(?:(?!\ufeff)[\s\x85])+$/g, '')
const letters = /[\p{L}\p{N}]/u

export async function round(r, servers) {
  const w = await new World(r, servers).begin()
  const card = w.ids.card[1], at = '/api/v1/cards/' + card
  let description = 'one two\n\nthree', title = 'Card 1'
  for (let i = 0; i < 12; i++) {
    const t = r.chance(50) ? markdown(r) : text(r, true)
    const who = r.pick(['agent', 'person'])
    const a = await servers.ask('save a description', { method: 'PATCH', path: at, who, body: { description: t } })
    if (a.status < 300) description = saved(t)
    else if (a.status !== 422) throw new Wrong(`a description is answered with ${a.status}`)
    else if (!t.includes('\0') && [...t].length <= 200_000) throw new Wrong(`a good description is refused: ${a.text}`)

    const n = text(r)
    const b = await servers.ask('save a title', { method: 'PATCH', path: at, who, body: { title: n } })
    if (b.status < 300) title = b.json.title
    if (b.status < 300 && (/[\r\n\0]/.test(title) || title !== trim(title) || [...title].length > 500)) throw new Wrong(`this title isn’t one line: ${JSON.stringify(title)}`)

    const said = text(r, true)
    const c = await servers.ask('comment', { method: 'POST', path: at + '/comments', who, body: { id: r.id(), text: said } })
    if (c.status < 300) same('a comment', c.json.text, trim(saved(said)))
    await replace()
    if (r.chance(30)) await servers.ask('add a checklist', { method: 'POST', path: at + '/checklists', body: { id: r.id(), name: text(r) } })
  }
  const v = await w.must('get a card', { path: at, who: 'person' })
  same('the title', v.card.title, title)
  same('the description', v.description, description)
  w.see(at, { status: 200, json: v })
  await servers.ask('get the history', { path: at + '/history' })
  const told = await w.must('get the activity', { path: `/api/v1/boards/${w.board}/activity`, who: 'person' })
  if (/(?<!\\)(\\\\)*\\u0000/.test(JSON.stringify(told))) throw new Wrong('the activity has a character that can’t be shown')
  await page(v.card.code)
  const word = title.split(/\s+/).find((x) => letters.test(x) && /^[\x21-\x7e]+$/.test(x))
  if (word) {
    const found = await servers.ask('find a card', { path: `/api/v1/cards?board=${w.board}&text=${encodeURIComponent(word)}` })
    if (found.status === 200 && !JSON.stringify(found.json).includes(v.card.code)) throw new Wrong(`${JSON.stringify(word)} doesn’t find the card called ${JSON.stringify(title)}`)
  }
  await w.end()

  /** Changes a part of the description, and works out what should come out. */
  async function replace() {
    const chars = [...description]
    if (!chars.length) return
    const from = r.int(chars.length), old = chars.slice(from, from + 1 + r.int(12)).join(''), now = r.chance(30) ? '' : text(r)
    const a = await servers.ask('replace a part', { method: 'PATCH', path: at, body: { replace: [{ old, new: now }] } })
    const once = description.split(old).length === 2
    if (a.status < 300) {
      if (!once) throw new Wrong(`it replaced ${JSON.stringify(old)}, which isn’t there exactly once`)
      description = description.replace(old, () => saved(now))
    }
    const got = await w.must('get a card', { path: at })
    same('the description after replacing a part', got.description, description)
  }

  /** The page has the title in it, and all of the card as data. Neither may end early. */
  async function page(code) {
    const a = await servers.ask('open a card', { path: '/b/' + code, who: 'person', same: false })
    if (a.status !== 200) throw new Wrong(`the page of a card answers ${a.status}`)
    const boot = /<script type="application\/json" id="boot">([^<]*)<\/script>/.exec(a.text)
    if (!boot) throw new Wrong('the data in the page ends early')
    const has = JSON.parse(boot[1])
    same('the title in the page', has.card.card.title, title)
    same('the description in the page', has.card.description, description)
    const name = /<title>([^<]*)<\/title>/.exec(a.text)?.[1]
    const plain = name?.replace(/&(?:#(\d+)|#x([0-9a-f]+)|(\w+));/gi, (_, d, x, n) => d ? String.fromCodePoint(d) : x ? String.fromCodePoint(parseInt(x, 16)) : { amp: '&', lt: '<', gt: '>', quot: '"', apos: "'" }[n])
    same('the title of the page', plain, `${title} · Boardie`)
    const without = await servers.ask('open the empty page', { path: '/', who: 'nobody', same: false })
    const tags = (t) => (t.match(/<\w+/g) ?? []).filter((x) => x !== '<link').length
    if (tags(a.text) !== tags(without.text)) throw new Wrong('a text adds elements to the page')
  }
}
