// Compile one executable for the current workflow.
import { createHash } from 'node:crypto'
import { copyFileSync, existsSync, readFileSync, readdirSync, statSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { execFileSync } from 'node:child_process'
import { build, zig } from './servers.mjs'

const program = process.argv[2]
if (!['integration', 'admin', 'zig', 'zig-testing'].includes(program)) throw new Error('Unknown program')
const to = '.servers/bin/' + program
if (program === 'integration') {
  execFileSync('server/integration/build', [zig()], { stdio: 'inherit' })
} else if (program === 'admin') {
  execFileSync(process.execPath, ['scripts/admin.mjs', 'integration'], { stdio: 'inherit' })
} else if (!process.env.BOARDIE_SERVERS || !process.env.BOARDIE_ZIG_TARGET || process.env.BOARDIE_ZIG_SOURCE) {
  copyFileSync(build(program), to)
} else {
  // Zig can recompile after unpacking its cache on another runner. Reuse a
  // portable binary only when both its bytes and all its inputs match.
  const binary = join(process.env.BOARDIE_SERVERS, 'bin', program)
  const stamp = binary + '.sha256'
  const inputs = createHash('sha256').update(JSON.stringify([program, process.env.BOARDIE_ZIG_TARGET]))
  function add(path) {
    if (statSync(path).isDirectory()) {
      for (const name of readdirSync(path).sort()) add(join(path, name))
    } else {
      const bytes = readFileSync(path)
      inputs.update(JSON.stringify([path, bytes.length])).update(bytes)
    }
  }
  // Keep in sync with server/build.zig. scripts/servers built the web files already.
  for (const path of [
    'scripts/build-check.mjs', 'scripts/servers', 'scripts/servers.mjs', 'server/libraries',
    'server/build.zig', 'server/src', 'internal/web/dist', 'web/openapi.json',
    'internal/mail', 'internal/api', 'internal/sqlite/migrations', 'internal/postgres/migrations',
  ]) add(path)
  const digest = () => inputs.copy().update(readFileSync(binary)).digest('hex')
  if (existsSync(binary) && existsSync(stamp) && readFileSync(stamp, 'utf8') === digest()) {
    console.log('Reusing', program, 'with identical build inputs')
  } else {
    build(program)
    writeFileSync(stamp, digest())
  }
  copyFileSync(binary, to)
}
