// Build one pinned published release and this checkout, then exercise both database updates
// and every backup/restore assertion in update.mjs. No publishing or remote refs.
//   node scripts/check-update.mjs <go|latest>
import { execFileSync, spawnSync } from 'node:child_process'
import { copyFileSync, existsSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'

const repo = resolve(import.meta.dirname, '..'), baseline = process.argv[2]
const releases = JSON.parse(readFileSync(new URL('./update-releases.json', import.meta.url), 'utf8'))
if (!['go', 'latest'].includes(baseline)) throw new Error('Choose go or latest from scripts/update-releases.json')
const release = releases[baseline]
if (!/^v\d+\.\d+\.\d+$/.test(release)) throw new Error('The update baseline must be a stable release tag')
const run = (command, args, options = {}) => execFileSync(command, args, { cwd: repo, stdio: 'inherit', ...options })
const commit = (ref) => execFileSync('git', ['rev-parse', '--verify', `${ref}^{commit}`], { cwd: repo, encoding: 'utf8' }).trim()
// A baseline must already exist locally, and must not be the candidate being released.
const revision = commit(`refs/tags/${release}`)
if (release === process.env.GITHUB_REF_NAME || revision === commit('HEAD')) throw new Error('The update baseline is the candidate release itself')
const key = `${process.arch}-${release}-${revision}`
if (process.argv[3] === '--cache-key') {
  console.log(key)
  process.exit(0)
}
const prefix = `boardie-update-${baseline}-${process.pid}`
const before = `${prefix}-before:check`, after = `${prefix}-after:check`, postgres = `${prefix}-postgres:check`
const folder = mkdtempSync(join(repo, '.boardie-update-'))
try {
  const archive = execFileSync('git', ['archive', `refs/tags/${release}`], { cwd: repo, maxBuffer: 100 << 20 })
  run('tar', ['-x', '-C', folder], { input: archive, stdio: ['pipe', 'inherit', 'inherit'] })
  // Save by image ID, so loading never restores a previous job's image tags.
  const cache = process.env.BOARDIE_UPDATE_CACHE && join(process.env.BOARDIE_UPDATE_CACHE, key)
  if (cache && existsSync(join(cache, 'id'))) {
    const id = readFileSync(join(cache, 'id'), 'utf8')
    if (!/^sha256:[a-f0-9]{64}$/.test(id)) throw new Error('Invalid baseline image ID')
    run('docker', ['load', '-i', join(cache, 'image.tar')])
    run('docker', ['tag', id, before])
  } else {
    run('docker', ['build', '-t', before, '--build-arg', `VERSION=${release.slice(1)}`, folder])
    if (cache) {
      mkdirSync(cache, { recursive: true })
      const id = execFileSync('docker', ['image', 'inspect', '-f', '{{.Id}}', before], { encoding: 'utf8' }).trim()
      run('docker', ['save', '-o', join(cache, 'image.tar'), id])
      writeFileSync(join(cache, 'id'), id)
    }
  }
  if (process.env.BOARDIE_CHECK_IMAGE) {
    run('docker', ['load', '-i', process.env.BOARDIE_CHECK_IMAGE])
    run('docker', ['tag', 'ghcr.io/ubermuda/boardie:' + (process.env.BOARDIE_CHECK_VERSION || 'check'), after])
  } else {
    run('docker', ['build', '-t', after, repo])
  }
  run('docker', ['build', '-t', postgres, '-'], { input: 'FROM postgres:18-alpine\n', stdio: ['pipe', 'inherit', 'inherit'] })
  // Use the release's compose files and today's backup tools, which must work on
  // both versions. These also name helper containers under the test's project.
  for (const name of ['backup', 'restore', 'check-backup']) copyFileSync(join(repo, 'scripts', name), join(folder, 'scripts', name))
  run(process.execPath, ['server/tests/update.mjs', folder, before, after, postgres])
} finally {
  rmSync(folder, { recursive: true, force: true })
  // Each run has names of its own, so they would pile up. The layers stay in the build cache.
  spawnSync('docker', ['image', 'rm', before, after, postgres], { stdio: 'ignore' })
}
