// Compile one executable for the current workflow.
import { createHash } from 'node:crypto'
import { copyFileSync, existsSync, mkdirSync, readFileSync, readdirSync, statSync, writeFileSync } from 'node:fs'
import { join } from 'node:path'
import { execFileSync } from 'node:child_process'
import { build, zig } from './servers.mjs'

const program = process.argv[2]
if (!['integration', 'admin', 'zig', 'zig-testing'].includes(program)) throw new Error('Unknown program')
const to = '.servers/bin/' + program

function compile() {
  if (program === 'integration') {
    execFileSync('server/integration/build', [zig()], { stdio: 'inherit' })
  } else if (program === 'admin') {
    execFileSync(process.execPath, ['scripts/admin.mjs', 'integration'], { stdio: 'inherit' })
  } else {
    return build(program)
  }
  return to
}

if (!process.env.BOARDIE_SERVERS || !process.env.BOARDIE_ZIG_TARGET || process.env.BOARDIE_ZIG_SOURCE) {
  const built = compile()
  if (built !== to) copyFileSync(built, to)
} else {
  // Zig can recompile after unpacking its cache on another runner. Reuse a
  // portable binary only when both its bytes and all its inputs match.
  const bin = join(process.env.BOARDIE_SERVERS, 'bin')
  const binary = join(bin, program)
  const stamp = binary + '.sha256'
  const inputs = createHash('sha256').update(JSON.stringify([program, process.platform, process.arch, process.env.BOARDIE_ZIG_TARGET]))
  function add(path) {
    if (statSync(path).isDirectory()) {
      for (const name of readdirSync(path).sort()) add(join(path, name))
    } else {
      const bytes = readFileSync(path)
      inputs.update(JSON.stringify([path, bytes.length])).update(bytes)
    }
  }
  for (const path of ['scripts/build-check.mjs', 'scripts/servers', 'scripts/servers.mjs']) add(path)
  // Native builds can read system headers and link installed libraries.
  if (program === 'integration' || program === 'admin') {
    inputs.update(JSON.stringify(execFileSync('apk', ['info', '-v'], { encoding: 'utf8' }).split('\n').sort()))
  }
  if (program === 'integration') {
    // translate-c generates .zig-cache/system.zig from system.h.
    for (const name of readdirSync('server/integration').sort()) {
      if (name !== '.zig-cache') add(join('server/integration', name))
    }
  } else {
    // Keep in sync with server/build.zig. Only the servers embed the web app.
    for (const path of [
      'server/libraries', 'server/build.zig', 'server/src', 'web/openapi.json',
      'internal/mail', 'internal/api', 'internal/sqlite/migrations', 'internal/postgres/migrations',
    ]) add(path)
    if (program === 'admin') {
      add('scripts/admin.mjs')
      add('internal/admin/files')
    } else add('internal/web/dist')
  }
  const digest = () => inputs.copy().update(readFileSync(binary)).digest('hex')
  if (existsSync(binary) && existsSync(stamp) && readFileSync(stamp, 'utf8') === digest()) {
    console.log('Reusing', program, 'with identical build inputs')
  } else {
    mkdirSync(bin, { recursive: true })
    const built = compile()
    if (built !== binary) copyFileSync(built, binary)
    writeFileSync(stamp, digest())
  }
  copyFileSync(binary, to)
}
