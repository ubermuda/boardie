import { useEffect, useState } from 'preact/hooks'
import { get } from './api'
import { Page } from './bar'
import { archiveChanged, problem, run } from './store'
import { toast } from './toast'
import type { ArchivedItem } from './types'
import { Act, plural, question, Wait } from './ui'

const tabs = [['', 'Everything'], ['card', 'Cards'], ['list', 'Lists'], ['board', 'Boards']] as const
const path = { card: 'cards', list: 'lists', board: 'boards' } as const

/** With those that were archived before their list. */
const cards = (a: Pick<ArchivedItem, 'count' | 'earlier'>) => a.count + a.earlier
const from = (a: ArchivedItem) => a.type === 'card' ? `Card from ${a.listName}, ${a.boardName}` : a.type === 'list' ? `List with ${plural(cards(a), 'card')}${a.earlier ? ` (${a.earlier} archived earlier)` : ''}, ${a.boardName}` : `Board with ${plural(a.count, 'list')}`

const forGood = 'This can’t be undone.'
/** What goes along when it is deleted. */
export function along(a: Pick<ArchivedItem, 'type' | 'count' | 'earlier' | 'earlierNames'>) {
  if (a.type === 'board') return `Everything on this board goes too, also what was archived earlier. ${forGood}`
  const all = cards(a)
  if (!all) return forGood
  const names = (a.earlierNames ?? []).map((t) => `“${t.length > 60 ? t.slice(0, 60) + '…' : t}”`), more = a.earlier - names.length
  if (more > 0) names.push(`${more} more`)
  const last = names.pop(), which = names.length > 1 ? `${names.join(', ')}, and ${last}` : names.length ? `${names[0]} and ${last}` : last
  return `Its ${plural(all, 'card')} ${all === 1 ? 'goes' : 'go'} too.${a.earlier ? ` ${a.count ? a.earlier : all === 1 ? 'It' : 'All of them'} ${a.earlier === 1 ? 'was' : 'were'} archived earlier: ${which}.` : ''} ${forGood}`
}

export function ArchiveScreen() {
  const [tab, setTab] = useState<string>('')
  const [items, setItems] = useState<ArchivedItem[] | null>(null)
  const [more, setMore] = useState(false)
  const load = async (before?: string) => {
    const q = new URLSearchParams({ ...(tab && { type: tab }), ...(before && { before }) })
    const page = await get<ArchivedItem[]>('/archive?' + q)
    setMore(page.length >= 50)
    setItems((was) => before && was ? [...was, ...page] : page)
  }
  const version = archiveChanged.value
  useEffect(() => {
    let old = false
    const t = setTimeout(() => { if (!old) load().catch(() => { problem.value = 'The archive couldn’t be loaded. Try again.' }) }, items ? 100 : 0)
    return () => { old = true; clearTimeout(t) }
  }, [tab, version])
  const gone = (a: ArchivedItem) => setItems((was) => was?.filter((x) => x.id !== a.id) ?? null)
  const restore = async (a: ArchivedItem) => { const ok = await run('POST', `/${path[a.type]}/${a.id}/restore`); if (ok) { gone(a); toast(`${a.name} is back`, 'back') } return ok }
  const remove = (a: ArchivedItem) => {
    question.value = { title: `Delete ${a.name}?`, text: along(a), label: 'Delete', wait: true, yes: async () => { if (await run('DELETE', `/${path[a.type]}/${a.id}`)) { gone(a); toast(`${a.name} is deleted`, 'deleted') } } }
  }
  return (
    <Page><div class="wrap thin">
      <h1>Archive</h1><p class="hint big gapped">Archived cards, lists and boards stay here until you restore or delete them.</p>
      <div class="tabs">{tabs.map(([id, label]) => <button key={id} class="tab" aria-pressed={tab === id} onClick={() => setTab(id)}>{label}</button>)}</div>
      {!items && <Wait />}
      {items?.length === 0 && <p class="none">Nothing archived here.</p>}
      {items?.map((a) => (
        <div class="row" key={a.id}>
          <div class="grow">{a.type === 'card' ? <a class="strong" href={'/b/' + a.code}>{a.name}</a> : <p class="strong">{a.name}</p>}<p class="hint">{from(a)}</p></div>
          <Act class="btn sm sec" act={() => restore(a)}>Restore</Act><button class="btn sm sec bad" onClick={() => remove(a)}>Delete</button>
        </div>
      ))}
      {more && <Act class="btn sec" quiet act={() => load(items!.at(-1)!.archivedAt).catch(() => { problem.value = 'The archive couldn’t be loaded. Try again.' })}>Show older</Act>}
    </div></Page>
  )
}
