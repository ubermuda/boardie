// Build the private beta admin program, or run each of its Zig tests on a fresh database.
import { execFileSync } from 'node:child_process'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join, resolve } from 'node:path'
import { startPostgres } from '../load/postgres.mjs'
import { zig } from './servers.mjs'

const [command, system, arch, version, commit] = process.argv.slice(2)
const tests = resolve('server/out/admin-tests')

function build(prefix, target) {
  const libraries = resolve(process.env.BOARDIE_SERVERS, 'libraries')
  execFileSync('server/libraries', [libraries], { stdio: 'inherit' })
  execFileSync(zig(), ['build', '-Dadmin', `-Dlibraries=${libraries}`, ...target, '-p', prefix], { cwd: 'server', stdio: 'inherit' })
}

function check(database, create) {
  const program = join(tests, 'bin/admin')
  const names = execFileSync(program, ['--cases'], { encoding: 'utf8' }).trim().split('\n')
  if (!names[0]) throw new Error('No admin test cases')
  for (const name of names) {
    const folder = mkdtempSync(join(tmpdir(), 'admin-'))
    try {
      const env = {
        PATH: process.env.PATH, BOARDIE_URL: 'http://localhost:1', BOARDIE_DATABASE_URL: create(name, folder),
        BOARDIE_TEAMS: 'true', BOARDIE_FILES: folder, BOARDIE_TEAM_FILES_MB: '500', BOARDIE_TEAM_TEXT_MB: '100',
        BOARDIE_SMTP_HOST: '127.0.0.1', BOARDIE_SMTP_PORT: '1', BOARDIE_SMTP_FROM: 'boardie@example.com',
      }
      execFileSync(program, ['--test', name], { env, stdio: 'pipe' })
    } catch (error) {
      console.error(name, database, error.stderr?.toString())
      throw error
    } finally {
      rmSync(folder, { recursive: true, force: true })
    }
  }
  console.log(`ok, ${names.length} admin tests on ${database}`)
}

if (command === 'integration') {
  build(resolve('.servers'), ['-Dcpu=baseline'])
} else if (command === 'build') {
  const os = { darwin: 'macos', linux: 'linux-gnu', alpine: 'linux-musl' }[system]
  const cpu = { amd64: 'x86_64', arm64: 'aarch64' }[arch]
  if (!os || !cpu) throw new Error('Choose linux, alpine, or darwin and amd64 or arm64')
  build(resolve('.'), [`-Dtarget=${cpu}-${os}`, `-Dversion=${version || 'dev'}`, `-Dcommit=${commit || ''}`, '-Doptimize=safe'])
} else if (command === 'test') {
  build(tests, ['-Dtesting'])
  check('SQLite', (_, folder) => `sqlite:${folder}/admin.db`)
  const db = await startPostgres()
  try {
    check('PostgreSQL 18', name => { db.create(name); return db.address(name) })
  } finally { await db.stop() }
} else if (command === 'postgres') {
  // On CI, scripts/with-postgres supplies a new server on the container's loopback.
  const url = process.env.BOARDIE_TEST_POSTGRES_URL
  if (!url) throw new Error('Run with scripts/with-postgres')
  check('PostgreSQL ' + system, name => {
    execFileSync('createdb', ['--maintenance-db', url, name])
    const address = new URL(url)
    address.pathname = '/' + name
    return address.href
  })
} else throw new Error('Choose build or test')
