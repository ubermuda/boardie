// Record once from this checkout's Go server. Never used automatically by a check.
//   scripts/servers scripts/record-zig-answers.mjs
import { execFileSync } from 'node:child_process'
import { copyFileSync, mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { build } from './servers.mjs'

const repo = resolve(import.meta.dirname, '..')
const out = mkdtempSync(join(tmpdir(), 'zigmain-record-'))
process.env.OUT = out
try {
  const { captureSeed, restoreSeed } = await import('../server/tests/fixture.mjs')
  mkdirSync(join(out, 'bin'))
  copyFileSync(build('go'), join(out, 'bin/go'))
  const run = (...args) => execFileSync(process.execPath, args, { cwd: repo, env: process.env, stdio: 'inherit' })
  run('server/tests/seed.mjs', '--record')
  const commit = execFileSync('git', ['rev-parse', 'HEAD'], { cwd: repo, encoding: 'utf8' }).trim()
  const fixture = captureSeed(commit)
  // The recorder and replay both use a seed without live credentials.
  restoreSeed(fixture)
  writeFileSync(join(out, 'recording.json'), JSON.stringify(fixture))
  run('server/tests/check.mjs', '--record')
} finally {
  rmSync(out, { recursive: true, force: true })
}
