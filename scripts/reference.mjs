// Extract a historical binary without starting the image or publishing any ports.
import { execFileSync } from 'node:child_process'
import { mkdirSync, renameSync } from 'node:fs'
import releases from './update-releases.json' with { type: 'json' }

const args = process.argv.slice(2).flatMap(arg => arg.startsWith('--against=') ? ['--against', arg.slice(10)] : [arg])
const run = (...cmd) => execFileSync('docker', cmd, { encoding: 'utf8', stdio: ['ignore', 'pipe', 'inherit'] }).trim()
function extract({ tag, digest }, name) {
  if (!/^v\d+\.\d+\.\d+$/.test(tag)) throw new Error('Expected a release tag')
  const image = 'ghcr.io/ubermuda/boardie:' + tag.slice(1) + (digest ? '@' + digest : '')
  const id = run('create', image)
  try {
    mkdirSync('.servers/bin', { recursive: true })
    const path = '.servers/bin/' + name
    run('cp', id + ':/usr/local/bin/boardie', path + '.' + id)
    renameSync(path + '.' + id, path)
  } finally {
    run('rm', '-v', id)
  }
}
if (args.includes('both') || args.includes('reference')) extract(releases.latest, 'reference')
const against = args.includes('--against') ? args[args.indexOf('--against') + 1] : ''
if (against === 'last' || /^v\d/.test(against)) {
  const release = against === 'last' ? releases.latest : Object.values(releases).find(x => x.tag === against) ?? { tag: against }
  extract(release, 'release-' + against)
}
