// Build the last Go release and this checkout, then exercise both database updates
// and every backup/restore assertion in update.mjs. No publishing or remote refs.
//   node scripts/check-update.mjs [v0.24.0]
import { execFileSync } from 'node:child_process'
import { copyFileSync, mkdtempSync, rmSync } from 'node:fs'
import { join, resolve } from 'node:path'

const repo = resolve(import.meta.dirname, '..'), release = process.argv[2] ?? 'v0.24.0'
if (!/^v\d+\.\d+\.\d+$/.test(release)) throw new Error('Give a local release tag, such as v0.24.0')
const run = (command, args, options = {}) => execFileSync(command, args, { cwd: repo, stdio: 'inherit', ...options })
// Fail before any build if this clone does not have the release.
run('git', ['rev-parse', '--verify', `${release}^{commit}`])
const folder = mkdtempSync(join(repo, '.zigmain-update-'))
try {
  const archive = execFileSync('git', ['archive', release], { cwd: repo, maxBuffer: 100 << 20 })
  run('tar', ['-x', '-C', folder], { input: archive, stdio: ['pipe', 'inherit', 'inherit'] })
  run('docker', ['build', '-t', 'zigmain-before:check', '--build-arg', `VERSION=${release.slice(1)}`, folder])
  run('docker', ['build', '-t', 'zigmain-after:check', repo])
  run('docker', ['build', '-t', 'zigmain-postgres:check', '-'], { input: 'FROM postgres:18-alpine\n', stdio: ['pipe', 'inherit', 'inherit'] })
  // Use the release's compose files and today's backup tools, which must work on
  // both versions. These also name helper containers under the test's project.
  for (const name of ['backup', 'restore', 'check-backup']) copyFileSync(join(repo, 'scripts', name), join(folder, 'scripts', name))
  run(process.execPath, ['server/tests/update.mjs', folder, 'zigmain-before:check', 'zigmain-after:check'])
} finally {
  rmSync(folder, { recursive: true, force: true })
}
