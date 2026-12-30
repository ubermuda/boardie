// On Linux, also in scripts/servers. Use the same compiler as the server.
import { execFileSync } from 'node:child_process'
import { copyFileSync, mkdirSync, renameSync } from 'node:fs'
import { randomUUID } from 'node:crypto'
import { dirname, join, resolve } from 'node:path'
import { zig } from './servers.mjs'

const bin = resolve('bin/cli')
const options = ['--dep', 'version', '-Mroot=cli/main.zig', '-Mversion=cli/testing.zig']

// Compile directly for checks. This avoids compiling Zig's build runner on cold hosts.
// Use a baseline CPU so the executable can travel to other integration runners.
export function buildCLI() {
  mkdirSync(bin, { recursive: true })
  const to = join(bin, 'boardie-cli'), part = to + '.' + randomUUID()
  const target = process.arch === 'arm64' ? 'aarch64-linux-musl' : 'x86_64-linux-musl'
  execFileSync(zig(), ['build-exe', '-O', 'ReleaseSafe', '-target', target, '-mcpu', 'baseline', '-fstrip', ...options, '-femit-bin=' + part], { stdio: 'inherit' })
  renameSync(part, to)
  return to
}

if (import.meta.main) {
  const [mode, target, version = 'dev', commit = ''] = process.argv.slice(2)
  const compiler = zig()
  if (mode === 'setup') {
    // GoReleaser invokes zig build for each target.
    mkdirSync(bin, { recursive: true })
    copyFileSync(join(dirname(compiler), 'LICENSE'), join(bin, 'NOTICE.txt'))
    console.log(dirname(compiler))
  } else if (mode === 'check') {
    execFileSync(compiler, ['fmt', '--check', 'cli'], { stdio: 'inherit' })
    execFileSync(compiler, ['test', ...options], { stdio: 'inherit' })
    const program = buildCLI()
    for (const test of ['network', 'shells']) execFileSync(process.execPath, [`scripts/cli-${test}.mjs`, program], { stdio: 'inherit' })
  } else if (mode === 'install' && target) {
    execFileSync(compiler, ['build', '-Dtarget=' + target, '-Dcpu=baseline', '-Doptimize=safe', '-Dversion=' + version, '-Dcommit=' + commit, '-p', bin], { cwd: 'cli', stdio: 'inherit' })
  } else {
    throw new Error('Choose check, setup, or install TARGET [VERSION COMMIT].')
  }
}
