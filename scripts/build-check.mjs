// Compile one executable for the current workflow. Only the asset comparison needs Go.
import { copyFileSync } from 'node:fs'
import { build } from './servers.mjs'

const program = process.argv[2]
if (!['go', 'zig', 'zig-testing'].includes(program)) throw new Error('Unknown program')
copyFileSync(build(program), '.servers/bin/' + program)
