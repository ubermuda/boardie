import { readFileSync } from 'node:fs'

// Include the alternate verbs inside formatted lines and the message passed
// to describe when restoring a previous description.
const source = readFileSync(new URL('../../server/src/boards.zig', import.meta.url), 'utf8')
const calls = source.match(/(?:w\.history|t\.describe)\([\s\S]*?\);/g) ?? []
export const historyLines = calls.flatMap(call =>
  [...call.matchAll(/"([^"]+)"/g)].map(m => m[1]!).filter(line => !line.startsWith('{s}')),
)
