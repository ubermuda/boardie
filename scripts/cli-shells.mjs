// Loads the completion of the command line tool in each shell that is on this computer, and tries it.
//   node scripts/cli-shells.mjs [program]
import { spawnSync } from 'node:child_process'
import { copyFileSync, mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { delimiter, join } from 'node:path'

const folder = mkdtempSync(join(tmpdir(), 'cli-shells-'))
process.on('exit', () => rmSync(folder, { recursive: true, force: true }))
copyFileSync(process.argv[2] ?? 'bin/cli/boardie-cli', join(folder, 'boardie'))
const env = { ...process.env, PATH: folder + delimiter + process.env.PATH, HOME: folder }
/** What is typed, and what has to be offered. */
const cases = [['boardie boa', 'board'], ['boardie card wor', 'working'], ['boardie board show --wi', '--with'], ['boardie card add x --list y --fi', '--first'], ['boardie completion po', 'powershell'], ['boardie card ', 'archive']]
const shells = {
  bash: (typed) => ['-c', `source <(boardie completion bash); COMP_WORDS=(${typed}${typed.endsWith(' ') ? "''" : ''}); COMP_CWORD=$((\${#COMP_WORDS[@]} - 1)); _boardie; printf '%s\\n' "\${COMPREPLY[@]}"`],
  // Its completion only runs while somebody types, so this looks at what it would show.
  zsh: (typed) => ['-fc', `compdef() { :; }; _describe() { print -l -- "\${(@)\${(P)3}%%:*}"; }; source <(boardie completion zsh); words=(${typed}${typed.endsWith(' ') ? "''" : ''}); CURRENT=\${#words}; _boardie`],
  fish: (typed) => ['-c', `boardie completion fish | source; complete -C '${typed}'`],
  pwsh: (typed) => ['-NoProfile', '-Command', `boardie completion powershell | Out-String | Invoke-Expression; (TabExpansion2 '${typed}' ${typed.length}).CompletionMatches.CompletionText`],
}
let wrong = 0
for (const [shell, args] of Object.entries(shells)) {
  if (spawnSync(shell, ['-c', 'exit'], { env }).error) { console.log(`       ${shell} isn't here`); continue }
  for (const [typed, want] of cases) {
    const { stdout, stderr } = spawnSync(shell, args(typed), { env, encoding: 'utf8', timeout: 60_000 })
    const got = stdout.split('\n').map((l) => l.split('\t')[0].trim()).filter(Boolean)
    const ok = typed.endsWith(' ') ? got.includes(want) && got.length > 5 : got.join() === want
    if (!ok) wrong++
    console.log(`${ok ? 'ok    ' : 'FAILED'} ${shell}: ${typed}${ok ? '' : `\n${stdout}${stderr}`}`)
  }
}
process.exit(wrong ? 1 : 0)
