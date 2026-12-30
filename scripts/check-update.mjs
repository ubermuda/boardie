// Pull one pinned published release and this checkout, then exercise both database updates
// and every backup/restore assertion in update.mjs. No publishing.
//   node scripts/check-update.mjs <legacy|latest>
import { execFileSync, spawn, spawnSync } from 'node:child_process'
import { once } from 'node:events'
import net from 'node:net'
import { copyFileSync, mkdtempSync, readFileSync, rmSync } from 'node:fs'
import { join, resolve } from 'node:path'

const repo = resolve(import.meta.dirname, '..'), baseline = process.argv[2]
const releases = JSON.parse(readFileSync(new URL('./update-releases.json', import.meta.url), 'utf8'))
if (!['legacy', 'latest'].includes(baseline)) throw new Error('Choose legacy or latest from scripts/update-releases.json')
const { tag: release, digest } = releases[baseline]
if (!/^sha256:[a-f0-9]{64}$/.test(digest)) throw new Error('Expected a pinned image')
if (!/^v\d+\.\d+\.\d+$/.test(release)) throw new Error('The update baseline must be a stable release tag')
const run = (command, args, options = {}) => execFileSync(command, args, { cwd: repo, stdio: 'inherit', ...options })
const commit = (ref) => execFileSync('git', ['rev-parse', '--verify', `${ref}^{commit}`], { cwd: repo, encoding: 'utf8' }).trim()
// A baseline must already exist locally, and must not be the candidate being released.
const revision = commit(`refs/tags/${release}`)
if (revision !== releases[baseline].commit) throw new Error('Baseline tag does not match its pinned commit')
if (release === process.env.GITHUB_REF_NAME || revision === commit('HEAD')) throw new Error('The update baseline is the candidate release itself')
const prefix = `boardie-update-${baseline}-${process.pid}`
const before = `${prefix}-before:check`, after = `${prefix}-after:check`, postgres = `${prefix}-postgres:check`
const folder = mkdtempSync(join(repo, '.boardie-update-'))
try {
  const archive = execFileSync('git', ['archive', `refs/tags/${release}`], { cwd: repo, maxBuffer: 100 << 20 })
  run('tar', ['-x', '-C', folder], { input: archive, stdio: ['pipe', 'inherit', 'inherit'] })
  const image = 'ghcr.io/ubermuda/boardie:' + release.slice(1) + '@' + digest
  run('docker', ['pull', image])
  run('docker', ['tag', image, before])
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
  // Reserve both loopback ports together so the two projects get distinct addresses.
  const files = ['compose.yaml', 'compose.sqlite.yaml']
  const sockets = files.map(() => net.createServer().listen(0, '127.0.0.1'))
  let ports
  try {
    await Promise.all(sockets.map(socket => once(socket, 'listening')))
    ports = sockets.map(socket => socket.address().port)
  } finally {
    for (const socket of sockets) socket.close()
  }
  // Keep the shared release files and images until both projects have shut down.
  const results = await Promise.allSettled(files.map(async (file, i) => {
    const child = spawn(process.execPath, ['server/tests/update.mjs', folder, before, after, postgres, file, String(ports[i])], { cwd: repo, stdio: 'inherit' })
    const [code, signal] = await once(child, 'exit')
    if (code !== 0) throw new Error(`${file} update failed (${signal ?? code})`)
  }))
  for (const result of results) if (result.status === 'rejected') throw result.reason
} finally {
  rmSync(folder, { recursive: true, force: true })
  // Each run has names of its own, so they would pile up. The layers stay in the build cache.
  spawnSync('docker', ['image', 'rm', before, after, postgres], { stdio: 'ignore' })
}
