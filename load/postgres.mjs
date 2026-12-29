// A PostgreSQL of its own, in a temporary folder, so that nothing else is touched.
import { execFileSync, spawn } from 'node:child_process'
import { chownSync, mkdtempSync, readdirSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { setTimeout as sleep } from 'node:timers/promises'

// Where Debian and Alpine keep the programs.
const folders = () => ['/usr/lib/postgresql', '/usr/libexec'].flatMap((at) => {
  try { return readdirSync(at).filter((v) => /^(postgresql)?\d+$/.test(v)).sort().reverse().flatMap((v) => [`${at}/${v}/bin`, `${at}/${v}`]) } catch { return [] }
})

export async function startPostgres(port = 54329) {
  const folder = mkdtempSync(join(tmpdir(), 'boardie-postgres-'))
  const env = { ...process.env, PATH: [process.env.PATH, ...folders()].join(':'), PGUSER: 'postgres', PGHOST: '127.0.0.1', PGPORT: String(port), LC_ALL: 'C' }
  // It refuses to run as root.
  const as = process.getuid() === 0 ? { uid: 65534, gid: 65534 } : {}
  const run = (command, ...args) => execFileSync(command, args, { env, cwd: '/', stdio: ['ignore', 'ignore', 'pipe'] })
  if (as.uid) chownSync(folder, as.uid, as.gid)
  execFileSync('initdb', ['-D', folder, '-U', 'postgres', '-A', 'trust', '--encoding=UTF8', '--locale=C.UTF-8', '--no-sync'], { env, cwd: '/', ...as, stdio: ['ignore', 'ignore', 'pipe'] })
  const child = spawn('postgres', ['-D', folder, '-p', String(port), '-c', 'listen_addresses=127.0.0.1', '-c', 'unix_socket_directories=', '-c', 'max_connections=200'], { env, cwd: '/', ...as, stdio: 'ignore' })
  const clean = () => { child.kill('SIGQUIT'); rmSync(folder, { recursive: true, force: true, maxRetries: 20, retryDelay: 100 }) }
  process.on('exit', clean)
  for (let i = 0; ; i++) {
    try { run('psql', '-c', 'SELECT 1'); break } catch (e) { if (i > 100 || child.exitCode !== null) throw e }
    await sleep(100)
  }
  return {
    stop: async () => {
      if (child.exitCode === null && child.signalCode === null) {
        const ended = new Promise((ok) => child.once('close', ok))
        child.kill('SIGQUIT')
        await ended
      }
      clean()
      process.off('exit', clean)
    },
    address: (name) => `postgres://postgres@127.0.0.1:${port}/${name}?sslmode=disable`,
    create: (name, from = 'template1') => run('createdb', '-T', from, name),
    drop: (name) => run('dropdb', '--force', name),
  }
}
