import { Check, Clip, icon, Plus, Speech, Text } from './ui'

const line = { 'stroke-linecap': 'round', 'stroke-linejoin': 'round' }
const Move = icon(14, <path d="M1.5 7h11M8.5 3l4 4-4 4" />, line)
const Box = icon(14, <><rect x="1" y="1.5" width="12" height="3.5" rx="1" /><path d="M2.2 5v6.5a1 1 0 0 0 1 1h7.6a1 1 0 0 0 1-1V5M5.5 8h3" /></>, line)
const Back = icon(14, <path d="M4.5 1.5l-3 3 3 3M1.5 4.5H8a4 4 0 0 1 0 8H4.5" />, line)
export const Pencil = icon(14, <path d="M2 12l.7-3L9.5 2.2a1.3 1.3 0 0 1 1.9 0l.4.4a1.3 1.3 0 0 1 0 1.9L5 11.3z" />, line)
const Bin = icon(14, <path d="M1.5 3.5h11M5 3.5v-2h4v2M3 3.5l.6 9h6.8l.6-9" />, line)
const Unticked = icon(14, <rect x="1" y="1" width="12" height="12" rx="3" />)
export const Checklist = icon(14, <path d="M1 3.5l1.2 1.2L4.5 2M1 10l1.2 1.2 2.3-2.7M7 3.5h6M7 10h6" />, line)

export const Clock = icon(14, <><circle cx="7" cy="7" r="5.8" /><path d="M7 3.8V7l2.2 1.4" /></>, line)

// The server writes a fixed phrase first, and names come after it, so the
// first words tell what happened. The first match counts.
const kinds: [RegExp, typeof Text][] = [
  [/^(removed|deleted) /, Bin],
  [/^moved /, Move],
  [/^archived /, Box],
  [/^restored /, Back],
  [/^added this card/, Plus],
  [/^renamed this card/, Pencil],
  [/^(added a|changed the) description/, Text],
  [/^ticked /, Check],
  [/^unticked /, Unticked],
  [/^(commented|edited a comment)/, Speech],
  [/^attached /, Clip],
  [/^(added|renamed|changed) (the (checklist|item) |“)/, Checklist],
]
export const pastIcon = (text: string) => kinds.find(([words]) => words.test(text))?.[1] ?? Pencil
