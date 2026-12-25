import { useState } from 'preact/hooks'
import { Bar } from './bar'
import { numberOf } from './codes'
import { pastIcon } from './past'
import { lines, type Line } from './recap'
import { codeOf } from './store'
import { Auto, plural, Time, who } from './ui'

const cards = 6, each = 3

/** The changes, together for each card, with the latest on top. */
export function RecapList() {
  const [all, setAll] = useState(false)
  const groups = new Map<string, Line[]>()
  for (const l of lines.value) { const g = groups.get(l.card ?? ''); g ? g.push(l) : groups.set(l.card ?? '', [l]) }
  const shown = [...groups].slice(0, all ? undefined : cards), hidden = groups.size - shown.length
  return <>
    <div class="told">
      {shown.map(([id, did]) => {
        // An archived card isn't on the board, and then the event knows its code.
        const code = codeOf(id) || did[0]!.code
        const inside = <>
          <span class="on"><b>{id ? did[0]!.title : 'Lists and board'}</b>{code && <span class="cid">#{numberOf(code)}</span>}</span>
          {did.slice(0, each).map((l) => {
            const Icon = pastIcon(l.did)
            return <span class="did" key={l.did + l.actor.name}><Icon /><span>{who(l.actor)}{l.actor.automated && <> <Auto /></>} {l.did} <Time at={l.at} /></span></span>
          })}
          {did.length > each && <span class="hint">And {plural(did.length - each, 'more change')}</span>}
        </>
        return code && !did.some((l) => l.gone) ? <a href={'/b/' + code} key={id}>{inside}</a> : <div key={id}>{inside}</div>
      })}
      {hidden > 0 && <button onClick={() => setAll(true)}>Show {hidden} more</button>}
    </div>
    <Bar />
  </>
}
