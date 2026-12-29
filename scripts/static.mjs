import { execFileSync } from 'node:child_process'
import { dirname } from 'node:path'
import { zig } from './servers.mjs'

const run = (cmd, args) => execFileSync(cmd, args, { stdio: 'inherit' })
const compiler = zig()
process.env.PATH = dirname(compiler) + ':' + process.env.PATH
if (!process.argv.includes('--write')) {
  run(compiler, ['fmt', '--check', 'server/src', 'server/integration', 'scripts/notices', 'demo/load', 'cli'])
  run('demo/load/build', ['/tmp/demo-load'])
}
run(compiler, ['build-exe', 'scripts/notices/main.zig', '-lc', '-femit-bin=/tmp/notices'])
run('/tmp/notices', ['-web', '-o', process.argv.includes('--write') ? 'internal/web/dist/licenses.txt' : '/tmp/licenses.txt'])
