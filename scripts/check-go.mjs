// The retained Go programs, without command speed tests or Docker-in-Docker.
//   scripts/servers scripts/check-go.mjs
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { startPostgres } from '../load/postgres.mjs'

const repo = resolve(import.meta.dirname, '..'), folder = mkdtempSync(join(tmpdir(), 'zigmain-go-'))
const postgres = await startPostgres()
const env = { ...process.env, CGO_ENABLED: '0', GOFLAGS: '-buildvcs=false', BOARDIE_TEST_POSTGRES_URL: postgres.address('postgres') }
const run = (...args) => execFileSync('go', args, { cwd: repo, env, stdio: 'inherit' })
try {
  run('build', '-o', folder + '/', './cmd/...')
  run('-C', 'demo', 'build', '-o', join(folder, 'demo'), '.')
  const generated = execFileSync('go', ['run', './cmd/boardie', 'openapi'], { cwd: repo, env })
  assert.deepEqual(generated, readFileSync(join(repo, 'web/openapi.json')), 'The reserved Go OpenAPI gate must still pass')
  run('vet', './...')
  run('test', './internal/...')
  run('test', './cmd/...', '-skip', '^TestSpeedAndMemory$')
  run('-C', 'demo', 'vet', './...')
  run('-C', 'demo', 'test', './...')
  env.BOARDIE_TEST_DATABASE = 'sqlite'
  run('test', './internal/app', './internal/admin')
} finally {
  await postgres.stop()
  rmSync(folder, { recursive: true, force: true })
}
