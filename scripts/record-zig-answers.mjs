// Record once from an explicitly supplied historical server. Never used automatically by a check.
//   scripts/servers scripts/record-zig-answers.mjs .servers/bin/historical COMMIT
import { execFileSync } from 'node:child_process'
import { copyFileSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'

const [, , binary, commit] = process.argv
if (!binary || !/^[a-f0-9]{40}$/.test(commit)) throw new Error('Provide a historical server binary and its full commit ID')

const repo = resolve(import.meta.dirname, '..')
const out = mkdtempSync(join(tmpdir(), 'boardie-record-'))
process.env.OUT = out
try {
  const { captureSeed, restoreSeed } = await import('../server/tests/fixture.mjs')
  mkdirSync(join(out, 'bin'))
  copyFileSync(binary, join(out, 'bin/go'))
  const run = (...args) => execFileSync(process.execPath, args, { cwd: repo, env: process.env, stdio: 'inherit' })
  run('server/tests/seed.mjs', '--record')
  const fixture = captureSeed(commit)
  // The recorder and replay both use a seed without live credentials.
  restoreSeed(fixture)
  writeFileSync(join(out, 'recording.json'), JSON.stringify(fixture))
  run('server/tests/check.mjs', '--record')
} finally {
  rmSync(out, { recursive: true, force: true })
}
