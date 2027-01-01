import { Archive, ArrowRight, Clock as ClockShape, ListChecks, Pencil, Square, Trash, Undo2, UserRound } from 'lucide'
import { Tag } from './label'
import { LinkIcon } from './links'
import { Check, Clip, Day, icon, Plus, Speech, Text } from './ui'

const Move = icon(ArrowRight), Box = icon(Archive), Back = icon(Undo2), Rename = icon(Pencil), Bin = icon(Trash), Unticked = icon(Square), Person = icon(UserRound)
export const Checklist = icon(ListChecks)
export const Clock = icon(ClockShape)

// The server writes a fixed phrase first, and names come after it, so the
// first words tell what happened. The first match counts.
const kinds: [RegExp, typeof Text][] = [
  [/^(set|removed) the due date/, Day],
  [/^(assigned|took|left) this card|^removed .* from this card$/s, Person],
  [/^(added|changed|removed) the label /, Tag],
  [/^(removed|deleted) /, Bin],
  [/^moved /, Move],
  [/^archived /, Box],
  [/^restored /, Back],
  [/^added (this card|the list)/, Plus],
  [/^renamed this card/, Rename],
  [/^(added a|changed the) description/, Text],
  [/^ticked /, Check],
  [/^unticked /, Unticked],
  [/^(commented|edited a comment)/, Speech],
  [/^attached /, Clip],
  [/^added the link /, LinkIcon],
  [/^(added|renamed|changed) (the (checklist|item) |“)/, Checklist],
]
export const pastIcon = (text: string) => kinds.find(([words]) => words.test(text))?.[1] ?? Rename
