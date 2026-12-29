// Zig counts inputs. Give each fuzzer at least the requested time after compilation.
import { execFileSync } from 'node:child_process'
import { zig } from './servers.mjs'

const seconds = Number(process.argv[2])
if (!Number.isFinite(seconds) || seconds <= 0) throw new Error('Expected a positive duration in seconds')
const run = (...args) => execFileSync(zig(), ['build', ...args], { cwd: 'server/tests/rules', stdio: 'inherit' })
for (const name of ['unused board codes', 'one line for excerpts and edits']) {
  const filter = '-Donly=' + name
  run(filter)
  const batch = () => run(filter, '--fuzz=1K')
  batch() // Include compiling the instrumented test in the warmup.
  const start = performance.now()
  do {
    batch()
  } while (performance.now() - start < seconds * 1000)
}
