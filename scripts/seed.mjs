// Fills a development install with an example account and boards: node scripts/seed.mjs
// Prints nothing secret: the account is owner@example.com, its password is below.
const base = process.env.BOARDIE ?? 'http://localhost:8090'
export const account = { email: 'owner@example.com', password: 'only-for-development' }
let cookie = ''
export async function call(method, path, body, headers = {}) {
  const r = await fetch(base + '/api/v1' + path, { method, headers: { 'Content-Type': 'application/json', cookie, ...headers }, body: body && JSON.stringify(body) })
  const c = r.headers.getSetCookie?.().find((c) => !c.includes('-known='))
  if (c) cookie = c.split(';')[0]
  const t = await r.text()
  if (!r.ok) throw new Error(`${method} ${path}: ${r.status} ${t}`)
  return t ? JSON.parse(t) : undefined
}
const s = await call('GET', '/session')
await call('POST', s.state === 'setup' ? '/setup' : '/session', account)
await call('PATCH', '/settings/sign-in', { localSignIn: 'ask' })
const many = Number(process.argv[2] ?? 0)
const board = async (name, color, lists) => {
  const b = await call('POST', '/boards', { name, color, lists: lists.map((l) => l[0]) })
  const v = await call('GET', '/boards/' + b.id)
  for (const [i, [, lc, cards]] of lists.entries()) {
    if (lc) await call('PATCH', '/lists/' + v.lists[i].id, { color: lc })
    for (const t of cards) await call('POST', `/lists/${v.lists[i].id}/cards`, typeof t === 'string' ? { title: t } : t)
  }
  return b
}
if (many) {
  const per = Math.ceil(many / 5)
  await board(`${many} cards`, 'forest', [1, 2, 3, 4, 5].map((l) => [`List ${l}`, '', Array.from({ length: per }, (_, i) => `Card ${l}.${i + 1} ${'with some more words '.repeat(i % 4)}`.trim())]))
} else {
  await board('Home renovation', 'blue', [
    ['To do', 'sky', ['Get three quotes for the kitchen', { title: 'Pick tiles for the bathroom', description: '## Shortlist\n\n- **Zellige**, off-white\n- Terrazzo\n\nMeasure the wall `2.4 m` first.' }, 'Order paint samples']],
    ['Doing', 'amber', ['Strip the wallpaper in the hall', 'Compare floor heating options']],
    ['Done', 'lime', ['Book the electrician']],
  ])
  await board('Reading list', 'plum', [['To read', '', ['A Pattern Language', 'The Design of Everyday Things']], ['Reading', '', ['How Buildings Learn']], ['Done', '', []]])
}
