// The server shipped in a release, built from its tag.
import { execFileSync } from 'node:child_process'
import { cpSync, existsSync, mkdirSync, mkdtempSync, renameSync, rmSync } from 'node:fs'
import { join, resolve } from 'node:path'

const repo = resolve(import.meta.dirname, '..'), github = 'https://github.com/ubermuda/boardie'
const run = (command, args, options) => execFileSync(command, args, { cwd: repo, maxBuffer: 1 << 30, stdio: ['pipe', 'pipe', 'inherit'], ...options })
const numbers = (tag) => tag.slice(1).split('.').map(Number)

/** `release` is a tag, or 'last' for the newest one that isn't this very commit. */
export function buildRelease(release) {
  const here = run('git', ['rev-parse', 'HEAD']).toString().trim()
  // A tag with a message has its commit on a second line, which ends in ^{}.
  const tags = {}
  for (const line of run('git', ['ls-remote', '--tags', github]).toString().trim().split('\n')) {
    const [commit, name] = line.split('\t'), tag = name.replace('refs/tags/', '').replace('^{}', '')
    if (/^v\d+\.\d+\.\d+$/.test(tag)) tags[tag] = commit
  }
  const tag = release !== 'last' ? release : Object.keys(tags).filter((t) => tags[t] !== here)
    .sort((a, b) => { const [x, y] = [numbers(a), numbers(b)]; return y[0] - x[0] || y[1] - x[1] || y[2] - x[2] })[0]
  if (!tags[tag]) throw new Error(`There is no release ${tag}.`)
  const cache = resolve(process.env.BOARDIE_SERVERS ?? join(repo, '.servers')), to = join(cache, 'bin', `release-${tags[tag]}`)
  if (!existsSync(to)) {
    console.error(`Building ${tag}…`)
    mkdirSync(join(cache, 'bin'), { recursive: true })
    const source = mkdtempSync(join(cache, 'release-'))
    try {
      run('git', ['fetch', '-q', '--depth=1', github, `+refs/tags/${tag}:refs/servers/${tag}`])
      run('tar', ['x', '-C', source], { input: run('git', ['archive', tags[tag]]) })
      // Use the same web app for both servers. Only the page is measured.
      cpSync(join(repo, 'internal/web/dist'), join(source, 'internal/web/dist'), { recursive: true })
      if (existsSync(join(source, 'server/build.zig')) || existsSync(join(source, 'experiments/languages/zig/build.zig'))) {
        // Use the release's compiler and library pins without overwriting the candidate.
        run(process.execPath, ['--input-type=module', '-e', "import { build } from './scripts/servers.mjs'; build('zig')"], {
          cwd: source, env: { ...process.env, BOARDIE_SERVERS: source, BOARDIE_ZIG_SOURCE: source },
        })
        renameSync(join(source, 'bin/zig'), to)
      } else {
        const program = join(source, 'bin/boardie')
        run('go', ['build', '-trimpath', '-buildvcs=false', '-ldflags', '-s -w', '-o', program, './cmd/boardie'], { cwd: source, env: { ...process.env, CGO_ENABLED: '0' } })
        renameSync(program, to)
      }
    } finally {
      rmSync(source, { recursive: true, force: true })
    }
  }
  return { name: tag, program: to }
}
