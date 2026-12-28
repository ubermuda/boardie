// Builds and starts a server for the tests that talk to a running one: the Go server from this
// folder, or the experimental one in Zig from the branch zig-server.
//
//   import { build, start } from '../scripts/servers.mjs'
//   build('zig')
//   const s = await start({ server: 'zig' })
//   await fetch(s.url + '/healthz')
//   await s.stop()
//
// The Zig server only runs on Linux. scripts/servers runs a script in a container that has
// everything, so only Docker and Node have to be installed.
import { execFileSync, spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import { chmodSync, existsSync, mkdirSync, mkdtempSync, readFileSync, renameSync, rmSync } from 'node:fs'
import net from 'node:net'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { setTimeout as sleep } from 'node:timers/promises'

const repo = resolve(import.meta.dirname, '..')
const cache = resolve(process.env.BOARDIE_SERVERS ?? join(repo, '.servers'))
const dist = join(repo, 'internal/web/dist')

const run = (command, args, options = {}) => execFileSync(command, args, { cwd: repo, stdio: ['ignore', 'pipe', 'inherit'], maxBuffer: 1 << 30, ...options })

/** Builds a server, 'go' or 'zig' ('zig-testing' listens to what Go's tests set), and returns the path of its program. A path to a program stays as it is. */
export function build(server) {
  if (!built.has(server)) built.set(server, make(server))
  return built.get(server)
}

const built = new Map()

function make(server) {
  if (!['go', 'zig', 'zig-testing'].includes(server)) {
    if (!existsSync(server)) throw new Error(`There is no server called ${server}. Say go, zig, or the path to a program.`)
    return resolve(server)
  }
  if (!existsSync(join(dist, 'index.html'))) {
    console.error('Building the web app…')
    const web = { cwd: join(repo, 'web') }
    if (!existsSync(join(repo, 'web/node_modules'))) run('npm', ['ci', '--no-audit', '--no-fund'], web)
    run('npm', ['run', '-s', 'build'], web)
  }
  mkdirSync(join(cache, 'bin'), { recursive: true })
  return server === 'go' ? buildGo() : buildZig(server === 'zig-testing')
}

function buildGo() {
  const to = join(cache, 'bin/go'), part = `${to}.${process.pid}`
  run('go', ['build', '-trimpath', '-buildvcs=false', '-ldflags', '-s -w', '-o', part, './cmd/boardie'], { env: { ...process.env, CGO_ENABLED: '0' } })
  renameSync(part, to)
  return to
}

/** The Zig server from this folder if it is here, as on the branch zig-server. BOARDIE_ZIG_SOURCE is another folder with it. */
function buildZig(testing = false) {
  if (process.platform !== 'linux') throw new Error('The Zig server only runs on Linux. Start this with scripts/servers, which uses a container.')
  const given = process.env.BOARDIE_ZIG_SOURCE ?? (existsSync(join(repo, 'experiments/languages/zig')) ? repo : undefined)
  let source = given && resolve(given), to = join(cache, testing ? 'bin/zig-testing' : 'bin/zig')
  if (!given) {
    const commit = newestZig()
    source = join(cache, 'source', commit)
    to += '-' + commit.slice(0, 12)
    if (existsSync(to)) return to
    if (!existsSync(source)) {
      const part = source + '.part'
      rmSync(part, { recursive: true, force: true })
      mkdirSync(part, { recursive: true })
      run('tar', ['x', '-C', part], { input: run('git', ['archive', commit]), stdio: ['pipe', 'pipe', 'inherit'] })
      renameSync(part, source)
    }
  }
  console.error(testing ? 'Building the Zig server for tests…' : 'Building the Zig server…')
  const folder = join(source, 'experiments/languages/zig'), libraries = join(cache, 'libraries'), out = join(cache, `zig-out.${process.pid}`)
  run(join(folder, 'libraries'), [libraries])
  run(zig(), ['build', '-Doptimize=safe', `-Dweb=${dist}`, `-Dlibraries=${libraries}`, ...(testing ? ['-Dtesting', '-Dversion=test'] : []), '-p', out], { cwd: folder })
  renameSync(join(out, 'bin/boardie'), to)
  rmSync(out, { recursive: true })
  return to
}

/** The Zig server's own tests, from this folder. `run` starts a program. */
export function zigTests(run) {
  build('zig') // gets Zig and the libraries
  return run(zig(), ['build', 'test', `-Dweb=${dist}`, `-Dlibraries=${join(cache, 'libraries')}`], { cwd: join(repo, 'experiments/languages/zig') })
}

/** The newest commit of the branch zig-server, or the one that is here when GitHub can't be reached. */
function newestZig() {
  try {
    run('git', ['fetch', '-q', '--depth=1', 'https://github.com/ubermuda/boardie', '+refs/heads/zig-server:refs/servers/zig'])
  } catch {
    console.error('The branch zig-server could not be fetched, so this uses the one from last time.')
  }
  return run('git', ['rev-parse', '--verify', 'refs/servers/zig']).toString().trim()
}

// The Zig project also publishes on PyPI, and those files never change.
const wheels = {
  x64: ['59/e3/2a34676370a11c36b7cd04ffb2439c1089c0530cf4b01408c77cf7f8d9c3/ziglang-0.17.1-py3-none-manylinux_2_12_x86_64.manylinux2010_x86_64.musllinux_1_1_x86_64.whl', 'ea6cc5d87b033cf0aedfbc8f9549a908cae6c50ac31f1698188fa48a74524b54'],
  arm64: ['91/72/bb7c4f098ba3e535fa2ebefd9f26327ba63fb0672562959255cb5dd37aff/ziglang-0.17.1-py3-none-manylinux_2_17_aarch64.manylinux2014_aarch64.musllinux_1_1_aarch64.whl', 'b7c5f02fccd40f89b999ee16a1f5ddced56e6182370f8affe494bcf8a28cf07e'],
}

/** The path of Zig 0.17.1, which is downloaded the first time. */
function zig() {
  const folder = join(cache, 'zig-0.17.1'), program = join(folder, 'ziglang/zig')
  if (existsSync(program)) return program
  if (!wheels[process.arch]) throw new Error(`There is no Zig here for ${process.arch}.`)
  const [path, sum] = wheels[process.arch], part = folder + '.part', file = part + '/zig.whl'
  rmSync(part, { recursive: true, force: true })
  mkdirSync(part, { recursive: true })
  console.error('Downloading Zig…')
  run('curl', ['-fsSL', '-o', file, 'https://files.pythonhosted.org/packages/' + path])
  if (createHash('sha256').update(readFileSync(file)).digest('hex') !== sum) throw new Error('The download of Zig has the wrong checksum.')
  run('unzip', ['-q', file, '-d', part])
  rmSync(file)
  chmodSync(join(part, 'ziglang/zig'), 0o755)
  renameSync(part, folder)
  return program
}

const freePort = () => new Promise((ok, fail) => {
  const s = net.createServer().on('error', fail).listen(0, '127.0.0.1', () => { const { port } = s.address(); s.close(() => ok(port)) })
})

/**
 * Starts a server and waits until it answers.
 *   server    'go', 'zig', or the path to a program
 *   data      a folder to use as it is, for the files and SQLite. Without one it is a new folder,
 *             which goes away with stop()
 *   database  the address of a PostgreSQL database, used as given. SQLite without one
 *   port      a free one without
 *   env       more settings, which win over the ones here
 *   command   what goes in front of the program, such as ['taskset', '-c', '0,1']
 *   onLog     gets what the server logs. The end of it is always in log()
 */
export async function start({ server = 'go', data, database = 'sqlite', port, env = {}, command = [], onLog } = {}) {
  const [program, ...args] = [...command, build(server)], own = !data
  data = data ? resolve(data) : mkdtempSync(join(tmpdir(), 'boardie-'))
  port ??= await freePort()
  mkdirSync(join(data, 'files'), { recursive: true })
  const began = performance.now()
  const child = spawn(program, args, {
    stdio: ['ignore', 'pipe', 'pipe'],
    env: {
      PATH: process.env.PATH, TMPDIR: tmpdir(),
      GOMEMLIMIT: '32MiB', // as in the image
      BOARDIE_URL: `http://localhost:${port}`,
      BOARDIE_LISTEN: `127.0.0.1:${port}`,
      BOARDIE_DATABASE_URL: database === 'sqlite' ? `sqlite:${data}/boardie.db` : database,
      BOARDIE_FILES: join(data, 'files'),
      BOARDIE_REQUESTS_PER_MINUTE: '100000000',
      ...env,
    },
  })
  let log = ''
  const keep = (d) => { log = (log + d).slice(-200_000); onLog?.(String(d)) }
  child.stdout.on('data', keep)
  child.stderr.on('data', keep)
  const s = {
    server, port, data, pid: child.pid, url: `http://localhost:${port}`,
    /** The end of what the server logged. */
    log: () => log,
    /** How the server ended, as { code, signal }, and undefined while it runs. */
    exited: undefined,
    /** How long it took to start, in milliseconds. */
    started: 0,
  }
  const kill = () => child.kill('SIGKILL')
  process.on('exit', kill)
  /** Resolves when the server ends, whoever ended it. */
  s.ended = new Promise((ok) => {
    child.on('error', (error) => { keep(String(error)); ok(s.exited ??= { code: null, signal: null, error }) })
    child.on('close', (code, signal) => ok(s.exited ??= { code, signal }))
  })
  s.stop = async () => {
    child.kill('SIGTERM')
    const slow = setTimeout(kill, 15_000)
    await s.ended
    clearTimeout(slow)
    process.off('exit', kill)
    if (own) rmSync(data, { recursive: true, force: true })
    return s.exited
  }
  while (!await fetch(`http://127.0.0.1:${port}/healthz`).then((r) => r.ok, () => false)) {
    if (s.exited || performance.now() - began > 60_000) {
      await s.stop()
      throw new Error(`The server ${server} didn’t start.\n${log}`)
    }
    await sleep(5)
  }
  s.started = performance.now() - began
  return s
}

/** How much memory a server uses now, in MB. Only on Linux. */
export const memory = (s) => Number(/VmRSS:\s+(\d+)/.exec(readFileSync(`/proc/${s.pid}/status`, 'utf8'))[1]) / 1024
