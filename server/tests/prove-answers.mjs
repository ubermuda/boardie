// Run after recording: one genuine replay, then the same replay with a wrong saved status.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { readFixture } from './fixture.mjs'

const replay = (file) => spawnSync(process.execPath, ['check.mjs', 'zig'], {
  cwd: import.meta.dirname, encoding: 'utf8', maxBuffer: 4 << 20,
  env: { ...process.env, ...(file ? { BOARDIE_ANSWERS: file } : {}) },
})
const good = replay()
assert.equal(good.status, 0, good.stdout + good.stderr)
const folder = mkdtempSync(join(tmpdir(), 'boardie-wrong-answer-'))
try {
  const fixture = readFixture(), first = JSON.parse(fixture.expected.answers[0])
  first.status = first.status === 200 ? 503 : 200
  fixture.expected.answers[0] = JSON.stringify(first)
  const file = join(folder, 'wrong.json')
  writeFileSync(file, JSON.stringify(fixture))
  const bad = replay(file)
  assert.equal(bad.status, 1, bad.stdout + bad.stderr)
  assert.match(bad.stdout, /1 differences/, bad.stdout + bad.stderr)
  console.log('Correct answers passed; changing one saved status failed.')
} finally {
  rmSync(folder, { recursive: true, force: true })
}
